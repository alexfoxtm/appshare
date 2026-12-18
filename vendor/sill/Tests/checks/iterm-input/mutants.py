"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/iterm-input/mutants/, never the file itself); the iterm-input check must fail
on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = "iterm-input"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

BINDING = "Sources/SillHost/ITermBinding.swift"
INPUT = "Sources/SillHost/ITermSessionInput.swift"
API = "Sources/SillHost/ITermLocalAPI.swift"
SOCKET = "Sources/SillHost/ITermWebSocket.swift"
PROTOCOL = "Sources/StreamProtocol/Input.swift"
HOST = [BINDING, INPUT, API, SOCKET]

MUTANTS = [
    # Which window the grant may type into.
    ("secure input no longer blocks a window", BINDING,
     "        guard !secureInput(), let input = bind() else { return .unavailable }",
     "        guard let input = bind() else { return .unavailable }"),
    ("a non-terminal window is unavailable", BINDING,
     "        guard terminalWindowIDs.contains(windowID) else { return .nonTerminalWindow }",
     "        guard terminalWindowIDs.contains(windowID) else { return .unavailable }"),
    ("an unknown window list is a non-terminal window", BINDING,
     "        guard let terminalWindowIDs else { return .unavailable }",
     "        guard let terminalWindowIDs else { return .nonTerminalWindow }"),

    # Which tab and session the target names.
    ("a tab in another session is the target", API,
     "            guard tabs.count == 1, let tab = tabs.first, tab.text(7) == session,",
     "            guard tabs.count == 1, let tab = tabs.first, tab.text(7) != session,"),
    ("a tab with a hidden-pane marker is the target", API,
     '                  tab.data(4).isEmpty || tab.text(4) == "-1",',
     '                  tab.data(4).isEmpty || tab.text(4) != "-1",'),
    ("a session counted twice in one tab is the target", API,
     "                  try sessionOccurrences(session, in: root, depth: 0) == 1 else { continue }",
     "                  try sessionOccurrences(session, in: root, depth: 0) >= 1 else { continue }"),
    ("a malformed window list is an empty list", API,
     "              list.descriptorType == typeAEList else { return nil }",
     "              list.numberOfItems >= 0 else { return nil }"),

    # What a sent text carries.
    ("a sent text may broadcast", API,
     "            bytes(1, Data(session.utf8)) + bytes(2, Data(text.utf8)) + number(3, 1)",
     "            bytes(1, Data(session.utf8)) + bytes(2, Data(text.utf8)) + number(3, 0)"),

    # What committed text may carry.
    ("empty text is typed", INPUT,
     "            guard !text.isEmpty, text.utf8.count <= 8 * 1024,",
     "            guard text.utf8.count <= 8 * 1024,"),
    ("text over 8 KiB is typed", INPUT,
     "            guard !text.isEmpty, text.utf8.count <= 8 * 1024,",
     "            guard !text.isEmpty, text.utf8.count <= 16 * 1024,"),
    ("a C1 control is typed", INPUT,
     "                      return value >= 0x20 && !(0x7f...0x9f).contains(value)\n"
     "                          && !(0x2028...0x202e).contains(value)",
     "                      return value >= 0x20\n"
     "                          && !(0x2028...0x202e).contains(value)"),
    ("a line separator is typed", INPUT,
     "                      return value >= 0x20 && !(0x7f...0x9f).contains(value)\n"
     "                          && !(0x2028...0x202e).contains(value)",
     "                      return value >= 0x20 && !(0x7f...0x9f).contains(value)"),

    # What a key may carry.
    ("a key-up types", INPUT,
     "        case .key(let usage, true, let modifiers):",
     "        case .key(let usage, _, let modifiers):"),
    ("a control key is mapped one lower", INPUT,
     "                    return UnicodeScalar(usage - 0x03).map(String.init)\n"
     "                case let extra",
     "                    return UnicodeScalar(usage - 0x04).map(String.init)\n"
     "                case let extra"),
    ("Ctrl-B needs no extras", INPUT,
     "                case let extra where keyExtras && extraControlUsages.contains(extra):",
     "                case let extra where extraControlUsages.contains(extra):"),
    ("Return types Escape", INPUT,
     '            case 0x28, 0x58: return "\\r"',
     '            case 0x28, 0x58: return "\\u{1b}"'),
    ("a shortcut is typed without extras", INPUT,
     "        case .terminalShortcut(let shortcut) where keyExtras:",
     "        case .terminalShortcut(let shortcut):"),

    # What survives a refit.
    ("a hidden window still gets text", INPUT,
     "            if windowIsLive() { apply(event) }",
     "            if true { apply(event) }"),
    ("a pointer is routed", INPUT,
     "        default:\n            break",
     "        default:\n            apply(event)"),

    # Which tty accepts input.
    ("a canonical echoing tty refuses input", INPUT,
     "        return attributes.c_lflag & tcflag_t(ECHO) != 0 || attributes.c_lflag & tcflag_t(ICANON) == 0",
     "        return attributes.c_lflag & tcflag_t(ECHO) != 0 && attributes.c_lflag & tcflag_t(ICANON) == 0"),

    # What the fence allows.
    ("a fence holds 17 writes", INPUT,
     "            guard active, canDispatch(), pending < 16 else { return false }",
     "            guard active, canDispatch(), pending < 17 else { return false }"),
    ("a field's extras are always available", INPUT,
     "    var extrasEpoch: UInt64? { lock.withLock { fieldInputActive ? nil : fieldEpoch } }",
     "    var extrasEpoch: UInt64? { lock.withLock { fieldEpoch } }"),
    ("a field's input is never marked active", INPUT,
     "            fieldInputActive = active",
     "            fieldInputActive = false"),

    # What the socket accepts.
    ("the socket peer is not checked", SOCKET,
     "              pidSize == MemoryLayout<pid_t>.size, actualPID == peerPID else {",
     "              pidSize == MemoryLayout<pid_t>.size else {"),
    ("the upgrade accepts another status", SOCKET,
     '                return status?.prefix(2) == ["HTTP/1.1", "101"]',
     '                return status?.prefix(2) == ["HTTP/1.1", "200"]'),
    ("a masked server frame is accepted", SOCKET,
     "            guard bytes[0] & 0xf0 == 0x80, bytes[1] & 0x80 == 0 else { return nil }",
     "            guard bytes[0] & 0xf0 == 0x80, bytes[1] & 0x80 != 0 else { return nil }"),
]


def compile_mutant(folder, rel, text):
    """Compiles the check in `folder` with `rel` replaced by `text`; returns (exe, log) or (None, log)."""
    mutated = os.path.join(folder, os.path.basename(rel))
    open(mutated, "w").write(text)
    library = os.path.join(folder, "libStreamProtocol.dylib")
    built = subprocess.run(["swiftc", "-swift-version", "5", "-emit-library", "-emit-module",
                            "-module-name", "StreamProtocol", os.path.join(ROOT, PROTOCOL),
                            "-o", library], cwd=folder, capture_output=True, text=True)
    if built.returncode != 0:
        return None, built.stdout + built.stderr
    exe = os.path.join(folder, "check")
    sources = [mutated if path == rel else os.path.join(ROOT, path) for path in HOST]
    built = subprocess.run(["swiftc", "-swift-version", "5", "-I", folder, "-L", folder,
                            "-lStreamProtocol", *sources, os.path.join(HERE, "main.swift"),
                            "-o", exe], cwd=folder, capture_output=True, text=True)
    if built.returncode != 0:
        return None, built.stdout + built.stderr
    return exe, ""


def run_mutant(folder, exe):
    """Runs the check against its socket fixture; returns (check status, fixture status, output)."""
    fixture = subprocess.Popen([sys.executable, os.path.join(HERE, "fixture.py"), "socket"],
                               cwd=folder, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    for _ in range(100):
        if os.path.exists(os.path.join(folder, "socket")):
            break
        time.sleep(0.02)
    env = dict(os.environ, DYLD_LIBRARY_PATH=folder)
    try:
        ran = subprocess.run([exe, "socket", str(fixture.pid)], cwd=folder, env=env,
                             capture_output=True, text=True, timeout=60)
        status, output = ran.returncode, ran.stdout + ran.stderr
    except subprocess.TimeoutExpired:
        status, output = -999, "the check timed out"
    try:
        fixture.communicate(timeout=15)
        fixture_status = fixture.returncode
    except subprocess.TimeoutExpired:
        fixture.kill()
        fixture.communicate()
        fixture_status = -999
    return status, fixture_status, output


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
    exe, log = compile_mutant(folder, rel, source.replace(old, new))
    if exe is None:
        print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
        continue
    status, fixture_status, output = run_mutant(folder, exe)
    hit = status != 0 or fixture_status != 0
    caught += hit
    detail = []
    if status != 0:
        detail.append(f"check exit {status}")
    if fixture_status != 0:
        detail.append(f"fixture exit {fixture_status}")
    last = next((line for line in reversed(output.splitlines()) if line.strip()), "")
    print(f"{'caught' if hit else 'MISSED'} {label}: {', '.join(detail) or 'both passed'}"
          f"{', e.g. ' + last[:110] if not hit and last else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
