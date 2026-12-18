"""Each mutant of the agent-app-reveal check's sources changes one behavior in its own copy of the
sources (under .build/checks/agent-app-reveal/mutants/, never the file itself); the check
(main.swift here) must fail on every one.
usage: mutants.py ROOT"""
import glob
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module  # noqa: E402  the checks' module builder and its module.txt reader

CHECK = "agent-app-reveal"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

A = "Sources/SillHost/AgentAppReveal.swift"
W = "Sources/SillHost/WindowPickerBroker.swift"
C = "Sources/SillHost/CatalogWindows.swift"

MUTANTS = [
    # Which first step an app gets, and what it is told when nothing can be revealed.
    ("Finder reopens like any app", A,
     '        case "com.apple.finder": .finder', '        case "com.apple.finder": .reopen'),
    ("TextEdit reopens like any app", A,
     '        case "com.apple.TextEdit": .textEdit', '        case "com.apple.TextEdit": .reopen'),
    ("Finder's note loses its window", A,
     '        case "com.apple.finder": "On your Mac, open a Finder window, then try again."',
     '        case "com.apple.finder": "On your Mac, open Finder, then try again."'),
    ("a pick that is not an app pick gets the menu note", A,
     "            appPick && firstStep(bundleID: bundleID) == .reopen",
     "            firstStep(bundleID: bundleID) == .reopen"),
    # The time the reveal has.
    ("a poll every 300 ms", A,
     "        static let pollInterval: TimeInterval = 0.15",
     "        static let pollInterval: TimeInterval = 0.3"),
    ("half the old activation wait", A,
     "        static let activationWait: TimeInterval = 1",
     "        static let activationWait: TimeInterval = 0.5"),
    ("reading the menu costs nothing", A,
     "        static let menuReadLimit: TimeInterval = 1",
     "        static let menuReadLimit: TimeInterval = 0"),
    ("a ticket with no switch keeps one second more", A,
     "            deadline = pickExpires - (switchingWindow ? 12.5 : 11.5)",
     "            deadline = pickExpires - (switchingWindow ? 12.5 : 10.5)"),
    # What counts as a document window.
    ("only a menu bar item is a document window", A,
     '        role == "AXWindow" && subrole == "AXStandardWindow"',
     '        role == "AXMenuBarItem" && subrole == "AXStandardWindow"'),
    # The failure line.
    ("a two-line note stays two lines", A,
     "        let message = failure?.note?.split(whereSeparator: \\.isNewline).joined(separator: \" \")",
     "        let message = failure?.note"),
    # Which window an app pick takes.
    ("the main title need not be unique", A,
     "            if named.count == 1 { return named[0].id }",
     "            if named.count >= 1 { return named[0].id }"),
    ("no main title takes the last window", A,
     "        return eligible.first?.id", "        return eligible.last?.id"),
    # The one bounds retry.
    ("a retry for any stage", A,
     "        stage == .grantBounds && !alreadyRetried && now < expires",
     "        stage != nil && !alreadyRetried && now < expires"),
    ("a retry at the expiry instant", A,
     "        stage == .grantBounds && !alreadyRetried && now < expires",
     "        stage == .grantBounds && !alreadyRetried && now <= expires"),
    ("a retry for another title", A,
     "            && original.windowID == candidate.windowID && original.title == candidate.title",
     "            && original.windowID == candidate.windowID"),
    # Which windows count as visible.
    ("an ordered-out window counts as visible", A,
     "        Set(windows.lazy.filter { $0.isOnScreen && CatalogWindows.lists($0.window, ownPID: ownPID) }.map(\\.id))",
     "        Set(windows.lazy.filter { CatalogWindows.lists($0.window, ownPID: ownPID) }.map(\\.id))"),
    ("a window's own process is not excluded", A,
     "CatalogWindows.lists($0.window, ownPID: ownPID)",
     "CatalogWindows.lists($0.window, ownPID: $0.window.pid)"),
    ("every visible window is new", A,
     "        previous.map { visible.subtracting($0) } ?? visible",
     "        visible"),
    ("a helper window is listed", C,
     "        isAppWindow(w, ownPID: ownPID) && helper(w) == nil",
     "        isAppWindow(w, ownPID: ownPID)"),
    # Whether the status menu may be opened.
    ("agent apps lose partial AX reveal", A,
     "        if hasAXWindows == nil, !agentApp, knownWindow() != false { return false }",
     "        if hasAXWindows == nil, agentApp, knownWindow() != false { return false }"),
    ("partial AX is treated as a verified window", A,
     "        return hasAXWindows != true && visibleIDs()?.isEmpty == true",
     "        return hasAXWindows == false && visibleIDs()?.isEmpty == true"),
    ("secure input still allows the menu", A,
     "        trusted && !secureInput && sameLaunch && windowless()",
     "        trusted && secureInput && sameLaunch && windowless()"),
    ("another launch still allows the menu", A,
     "        trusted && !secureInput && sameLaunch && windowless()",
     "        trusted && !secureInput && true && windowless()"),
    # Which menu command is the window command.
    ("Show is not a window verb", A,
     '        guard verbAndTarget.count == 2, ["open", "show"].contains(verbAndTarget[0]) else { return false }',
     '        guard verbAndTarget.count == 2, ["open"].contains(verbAndTarget[0]) else { return false }'),
    ("spaces are dropped instead of collapsed", A,
     "            text.split(whereSeparator: \\.isWhitespace).joined(separator: \" \").lowercased()",
     "            text.split(whereSeparator: \\.isWhitespace).joined(separator: \"\").lowercased()"),
    ("a toggle may be the window command", A,
     "        guard ![\"at login\", \"on login\", \"in menu bar\", \"menu bar icon\", \"dock icon\", \"in dock\"].contains(target)",
     "        guard true"),
    ("a window title without its window", A,
     "        return target == \"main window\" || (!name.isEmpty && (target == name || target == \"\\(name) window\"))",
     "        return target == \"main window\" || (!name.isEmpty && target == name)"),
    ("a marked command is eligible", A,
     "            return command.isMenuItem && command.enabled && !command.hasChildren && !command.hasMark",
     "            return command.isMenuItem && command.enabled && !command.hasChildren"),
    ("any of several commands wins", A,
     "        return matches.count == 1 ? matches.first : nil",
     "        return matches.first"),
    # Waiting for it.
    ("a retryable lookup ends polling", A,
     "            if result.choice != nil || (result.failure != nil && !result.retryLookup) || end - now() < 2 * Budget.pollInterval { break }",
     "            if result.choice != nil || result.failure != nil || end - now() < 2 * Budget.pollInterval { break }"),
    ("polling ignores whether the app still runs", A,
     "        while current() {", "        while true {"),
    # Resolving.
    ("a disallowed reveal still acts", A,
     "            allowed() && (budget?.actionFits(step, now: now()) ?? true)",
     "            (budget?.actionFits(step, now: now()) ?? true)"),
    ("a choice does not return", A,
     "            if let choice = result.choice { return (choice, nil) }\n",
     ""),
    ("a retryable failure returns", A,
     "            if let failure = result.failure, !result.retryLookup { return (nil, failure) }",
     "            if let failure = result.failure { return (nil, failure) }"),
    ("the menu is tried even with a window", A,
     "        if first == .reopen, !result.hasWindow, mayPerform(.statusMenu), perform(.statusMenu) {",
     "        if first == .reopen, mayPerform(.statusMenu), perform(.statusMenu) {"),
    ("an earlier catalog failure is forgotten", A,
     "        return (nil, result.failure ?? earlierFailure ?? unavailable())",
     "        return (nil, result.failure ?? unavailable())"),
    ("a wait ignores the budget",
     A, "            return budget?.waitUntil(step, now: began) ?? (began + Budget.wait(for: step))",
     "            return began + Budget.wait(for: step)"),
    # The picked app's ownership.
    ("a different bundle still matches",
     W, "            return launchMatches && ownsProcess(bundle: bundle)",
     "            return launchMatches"),
    ("a different launch still matches",
     W, "            return launchMatches && ownsProcess(bundle: bundle)",
     "            return ownsProcess(bundle: bundle)"),
]


def copied(folder: str, override: str, text: str) -> None:
    """Writes every module source into `folder` as module.py builds them, `override` in place of one."""
    for path in module.sources(CHECK, ROOT):
        rel = os.path.relpath(path, ROOT)
        source = text if rel == override else open(path).read()
        lines = [line for line in source.split("\n")
                 if line.strip() not in ("import StreamProtocol", "import SillAudio", "import SillHostCore")]
        open(os.path.join(folder, os.path.basename(path)), "w").write("\n".join(lines))
    shutil.copy(os.path.join(HERE, "main.swift"), os.path.join(folder, "main.swift"))


_, flags = module.module(CHECK)
shutil.rmtree(OUT, ignore_errors=True)
caught = 0
for index, (name, path, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, path)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times")
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    os.makedirs(folder, exist_ok=True)
    copied(folder, path, source.replace(old, new))
    build = subprocess.run(
        ["swiftc", "-O", *flags, *sorted(glob.glob(os.path.join(folder, "*.swift"))),
         "-o", os.path.join(folder, "check")],
        capture_output=True, text=True)
    if build.returncode != 0:
        first = build.stderr.strip().splitlines()[0] if build.stderr.strip() else ""
        print(f"DOES NOT COMPILE {label}: {first}")
        continue
    try:
        run = subprocess.run([os.path.join(folder, "check")], capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        caught += 1
        print(f"caught {label}: timed out")
        continue
    failures = [line for line in run.stdout.splitlines() if line.startswith("FAIL")]
    if run.returncode != 0:
        caught += 1
        first = failures[0][5:115] if failures else "no FAIL line"
        print(f"caught {label}: {len(failures)} failing, e.g. {first}")
    else:
        print(f"MISSED {label}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
