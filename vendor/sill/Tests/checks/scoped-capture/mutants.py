"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/scoped-capture/mutants/, never the file itself); the scoped-capture check
must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "scoped-capture"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

S = "Sources/SillHost/ScopedCaptureLifecycle.swift"
R = "Sources/SillHost/CaptureRestart.swift"

MUTANTS = [
    # ScopedCaptureRecovery: schedule, stability, permitted errors, and waking the display.
    ("recovery waits start at 0.5 s", S,
     "    private static let delays: [TimeInterval] = [0.25, 0.5, 1]",
     "    private static let delays: [TimeInterval] = [0.5, 0.5, 1]"),
    ("recovery makes a fourth try", S,
     "    private static let delays: [TimeInterval] = [0.25, 0.5, 1]",
     "    private static let delays: [TimeInterval] = [0.25, 0.5, 1, 2]"),
    ("a non-finite clock still schedules recovery", S,
     "        guard current, now.isFinite else { return nil }",
     "        guard current else { return nil }"),
    ("a stale recovery never starts a new count", S,
     "        if let recoveredAt, now - recoveredAt >= Self.stableDuration { attempt = 0 }\n"
     "        recoveredAt = nil",
     "        recoveredAt = nil"),
    ("the recovery domain is not checked", S,
     '        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&\n'
     "            [-3802, -3804, -3805, -3811, -3821].contains(code)",
     "        [-3802, -3804, -3805, -3811, -3821].contains(code)"),
    ("the system-stopped code is not recoverable", S,
     '        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&\n'
     "            [-3802, -3804, -3805, -3811, -3821].contains(code)",
     '        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&\n'
     "            [-3802, -3804, -3805, -3811].contains(code)"),
    ("the interrupted connection code is not recoverable", S,
     '        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&\n'
     "            [-3802, -3804, -3805, -3811, -3821].contains(code)",
     '        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&\n'
     "            [-3802, -3804, -3805, -3821].contains(code)"),
    ("a permission refusal is recoverable", S,
     '        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&\n'
     "            [-3802, -3804, -3805, -3811, -3821].contains(code)",
     '        errorDomain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" &&\n'
     "            [-3802, -3803, -3804, -3805, -3811, -3821].contains(code)"),
    ("recovery wakes with no permission", S,
     "        wakeAllowed && (displayAsleep || noDisplay)",
     "        displayAsleep || noDisplay"),
    ("recovery wakes only when the display is asleep", S,
     "        wakeAllowed && (displayAsleep || noDisplay)",
     "        wakeAllowed && displayAsleep"),

    # ScopedCaptureStream and ScopedCaptureWait: deadlines, failures, and late completions.
    ("ordinary start waits one second", S,
     "        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(5)",
     "        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(1)"),
    ("ordinary stop waits one second", S,
     "        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(3)",
     "        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(1)"),
    ("a scoped start ignores its deadline", S,
     "        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(5)",
     "        let deadline = ContinuousClock.now + .seconds(5)"),
    ("a scoped stop ignores its deadline", S,
     "        let deadline = requestedDeadline ?? ContinuousClock.now + .seconds(3)",
     "        let deadline = ContinuousClock.now + .seconds(3)"),
    ("a late start success is not retired", S,
     "            }, lateSuccess: { [weak self] in self?.retireCapture() })",
     "            })"),
    ("a timed-out start does not retire", S,
     "            retireCapture()\n"
     "            throw error",
     "            throw error"),
    ("a timed-out start reports success", S,
     "            retireCapture()\n"
     "            throw error",
     "            retireCapture()\n"
     "            return"),
    ("a start failure is reported as success", S,
     "        } else if let error {\n"
     "            continuation?.resume(throwing: error)\n"
     "        } else {\n"
     "            continuation?.resume()\n"
     "        }",
     "        } else {\n"
     "            continuation?.resume()\n"
     "        }"),
    ("an expired wait forgets that it expired", S,
     "            state = .expired\n"
     "            return continuation",
     "            state = .finished\n"
     "            return continuation"),

    # CaptureRestart: causes, retries, in-place restarts, schedule, and lines.
    ("another domain's system code is a system stop", R,
     "        guard domain == streamErrorDomain else { return .other(domain, code) }",
     "        guard domain == streamErrorDomain || code == -3821 else { return .other(domain, code) }"),
    ("the system-stopped code is an interruption", R,
     "        case -3821: return .system",
     "        case -3821: return .interrupted"),
    ("an interrupted connection is another error", R,
     "        case -3805, -3804: return .interrupted",
     "        case -3804: return .interrupted"),
    ("a missing capture source is another error", R,
     "        case -3815, -3814, -3813: return .gone",
     "        case -3814, -3813: return .gone"),
    ("a person's stop is just another error", R,
     "        case -3817: return .person\n",
     ""),
    ("a permission refusal is another error", R,
     "        case -3801, -3803: return .permission",
     "        case -3801: return .permission"),
    ("a timeout is not a no-answer cause", R,
     "        if error is ScopedCaptureWait.TimedOut { return .noAnswer }",
     "        if error is ScopedCaptureWait.TimedOut && false { return .noAnswer }"),
    ("a person's stop is retried", R,
     "        case .person, .permission: return false\n"
     "        case .system, .interrupted, .gone, .noAnswer, .other: return true",
     "        case .permission: return false\n"
     "        case .system, .interrupted, .gone, .noAnswer, .other, .person: return true"),
    ("an interrupted capture is not retried", R,
     "        case .system, .interrupted, .gone, .noAnswer, .other: return true",
     "        case .system, .gone, .noAnswer, .other: return true\n"
     "        case .interrupted: return false"),
    ("a system stop does not restart in place", R,
     "        case .interrupted, .noAnswer: return false\n"
     "        default: return true",
     "        case .system, .interrupted, .noAnswer: return false\n"
     "        default: return true"),
    ("an interrupted connection restarts in place", R,
     "        case .interrupted, .noAnswer: return false\n"
     "        default: return true",
     "        case .noAnswer: return false\n"
     "        default: return true"),
    ("the retry schedule ends at 10 seconds", R,
     "    static let delays: [TimeInterval] = [0.25, 1, 2, 4, 8, 15]",
     "    static let delays: [TimeInterval] = [0.25, 1, 2, 4, 8, 10]"),
    ("a five-second run starts a new count", R,
     "    static let lasted: TimeInterval = 10",
     "    static let lasted: TimeInterval = 4"),
    ("the capture-service words use the whole domain", R,
     '        let short = domain.split(separator: ".").last.map(String.init) ?? domain',
     "        let short = domain"),
    ("a quit deselects", R,
     "        guard wanted != nil, !context.quitting else { phase = .idle; return Decision(deselect: !context.quitting) }",
     "        guard wanted != nil, !context.quitting else { phase = .idle; return Decision(deselect: true) }"),
    ("an empty room still plans a try", R,
     "        guard context.devices > 0 else { phase = .idle; return Decision(deselect: true) }",
     "        guard context.devices >= 0 else { phase = .idle; return Decision(deselect: true) }"),
    ("a locked Mac's stop still plans a try", R,
     "        guard !context.locked else { phase = .idle; return Decision(deselect: true, line: Self.lockedLine) }",
     "        guard !context.locked || true else { phase = .idle; return Decision(deselect: true, line: Self.lockedLine) }"),
    ("an unretried stop still plans a try", R,
     "        guard Self.retried(cause) else {\n"
     "            phase = .stoppedHere(cause)\n"
     "            return Decision(deselect: true, line: Self.notRetriedLine(cause, code: code))\n"
     "        }",
     "        guard Self.retried(cause) || true else {\n"
     "            phase = .stoppedHere(cause)\n"
     "            return Decision(deselect: true, line: Self.notRetriedLine(cause, code: code))\n"
     "        }"),
    ("the first stop's line omits its next try number", R,
     '                        + "\\(Self.words(delay)) (try \\(tries + 1) of \\(Self.maxTries)).")',
     '                        + "\\(Self.words(delay)) (try \\(tries) of \\(Self.maxTries)).")'),
    ("a due try ignores its plan", R,
     "        guard p == plan, phase == .trying, wanted != nil else { return (nil, Decision()) }",
     "        guard phase == .trying, wanted != nil else { return (nil, Decision()) }"),
    ("a due try on a locked Mac is made anyway", R,
     "        if context.locked { end(); return (nil, Decision(line: Self.lockedLine)) }    // the lock's placeholder, if up, stays",
     "        if context.locked && false { end(); return (nil, Decision(line: Self.lockedLine)) }    // the lock's placeholder, if up, stays"),
    ("a due try does not count itself", R,
     "        tries += 1\n"
     "        return (tries, Decision())",
     "        return (tries, Decision())"),
    ("a recheck ignores its plan", R,
     "        guard p == plan, phase == .trying else { return Decision() }",
     "        guard phase == .trying else { return Decision() }"),
    ("a failed try counts as a start", R,
     "            lastCause = cause\n"
     "            lastTryStarted = false\n"
     "            plan += 1",
     "            lastCause = cause\n"
     "            lastTryStarted = true\n"
     "            plan += 1"),
    ("giving up after failed tries keeps stopping", R,
     "        default: return lastTryStarted ? .keepsStopping : .other",
     "        default: return .keepsStopping"),
    ("a display change ignores the try ceiling", R,
     "        tries = min(tries, Self.maxTries - 1)",
     "        tries = min(tries, Self.maxTries)"),
    ("a display change is not offered after giving up", R,
     "        guard wanted != nil, phase == .waitingForDisplay || phase == .gaveUp else { return Decision() }",
     "        guard wanted != nil, phase == .waitingForDisplay else { return Decision() }"),
    ("a display change waits a second", R,
     '        return Decision(tryIn: 0, line: "Capture: the displays changed; trying \\(what) again.")',
     '        return Decision(tryIn: 1, line: "Capture: the displays changed; trying \\(what) again.")'),
    ("a same-source pick ends the plan", R,
     "        case .trying, .waitingForDisplay, .gaveUp: if source != wanted { end() }",
     "        case .trying, .waitingForDisplay, .gaveUp: end()"),
    ("a person's stop is not ended by a pick", R,
     "        case .stoppedHere: end()\n"
     "        case .trying, .waitingForDisplay, .gaveUp: if source != wanted { end() }",
     "        case .stoppedHere: return\n"
     "        case .trying, .waitingForDisplay, .gaveUp: if source != wanted { end() }"),
    ("a stop with no display stays selected", R,
     '            return Decision(deselect: true, line: "Capture: no display is on; \\(what) starts again when one is.")',
     '            return Decision(deselect: false, line: "Capture: no display is on; \\(what) starts again when one is.")'),
    ("a waiting display's note is empty", R,
     '            return "No display is on. The desktop streams again when one is."',
     '            return ""'),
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
