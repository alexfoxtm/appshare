"""One-place mutants of Send File's outcome in the native menu (StatusItemController.swift,
StatusText.swift, FileTransferSender.swift); each must make the check fail. Usage: mutants.py ROOT.
Prints a caught/MISSED line per mutant and ends with "N of M mutants caught", which run_mutants in
common.sh reads.
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
MENU = "Sources/SillMenuBar/StatusItemController.swift"
WORDS = "Sources/SillMenuBar/StatusText.swift"
SENDER = "Sources/SillHost/FileTransferSender.swift"
RECEIVER = "Sources/SillHost/HostFileReceiver.swift"
SOURCES = [MENU, WORDS, SENDER, RECEIVER]

MUTANTS = [
    # The row each phase shows.
    ("the row's detail leaves the device out", MENU,
     'locked ? nil : "\\(name) · \\(StatusText.shortName(recipient))"',
     'locked ? nil : name'),
    ("a locked Mac still names the file and the device", MENU,
     'locked ? nil : "\\(name) · \\(StatusText.shortName(recipient))"',
     '"\\(name) · \\(StatusText.shortName(recipient))"'),
    ("shortName keeps the model in parentheses", WORDS,
     'let name = device.components(separatedBy: " (").first ?? device',
     'let name = device'),
    ("a waiting transfer is an action", MENU,
     'title: "Waiting for acceptance",\n                                  subtitle: detail(fileName, recipientName), enabled: false',
     'title: "Waiting for acceptance",\n                                  subtitle: detail(fileName, recipientName), enabled: true'),
    ("progress is a tenth of the fraction", MENU,
     "let fraction = totalBytes > 0 ? min(1, Double(sentBytes) / Double(totalBytes)) : 1",
     "let fraction = totalBytes > 0 ? min(1, Double(sentBytes) / Double(totalBytes)) / 10 : 1"),
    ("a completed outgoing transfer says Saved", MENU,
     'title: "Transfer verified"',
     'title: "Saved"'),
    ("a rejection is not called a failure", MENU,
     'title: "Couldn’t Send the File"',
     'title: "Send Failed"'),
    ("a rejection's row says nothing needs attention", MENU,
     "subtitle: locked ? nil : message, enabled: false, attention: true",
     "subtitle: locked ? nil : message, enabled: false, attention: false"),
    # What can be done with it.
    ("a finished transfer keeps its Cancel", MENU,
     "if status.isActive {",
     "if !status.isActive {"),
    ("Send File does not return after the transfer", MENU,
     '            if canSend { rows.append(MenuEntry(kind: .item, title: "Send File…", action: .sendFile)) }\n            rows.append(MenuEntry(kind: .item, title: "Dismiss",',
     '            rows.append(MenuEntry(kind: .item, title: "Dismiss",'),
    ("Dismiss clears whatever result is now shown", MENU,
     "action: .dismissFileTransfer(status.id, status.phase)",
     "action: .dismissFileTransfer(status.id, .idle)"),
    # Identity: an old action never touches a newer transfer.
    ("a changed result is cleared unseen", MENU,
     "!current.isActive && current.id == shown && current.phase == phase",
     "!current.isActive && current.id == shown"),
    ("an old result clears a new transfer", MENU,
     "!current.isActive && current.id == shown && current.phase == phase",
     "!current.isActive && current.phase == phase"),
    ("an old Cancel stops a newer transfer", MENU,
     "{\n        current.isActive && current.id == shown\n    }",
     "{\n        current.isActive\n    }"),
    ("the menu handler dismisses against a fresh result", MENU,
     "MenuBuilder.canDismiss(id, phase, current: current)",
     "MenuBuilder.canDismiss(id, phase, current: FileTransferStatus())"),
    ("the menu handler cancels against a fresh transfer", MENU,
     "MenuBuilder.canCancel(id, current: current)",
     "MenuBuilder.canCancel(id, current: FileTransferStatus())"),
    # Incoming rows keep their own token.
    ("incoming Reveal forgets its token", MENU,
     "action: .revealIncomingFile(incoming.token)",
     "action: .revealIncomingFile(UUID())"),
    ("incoming Dismiss forgets its token", MENU,
     'enabled: false, attention: true),\n                    MenuEntry(kind: .item, title: "Dismiss", action: .dismissIncomingFile(incoming.token))',
     'enabled: false, attention: true),\n                    MenuEntry(kind: .item, title: "Dismiss", action: .dismissIncomingFile(UUID()))'),
]


def build_and_run(root, path, source_text):
    """Compiles the check against ROOT with `path` replaced by `source_text`, then runs it there."""
    with tempfile.TemporaryDirectory() as t:
        for rel in SOURCES:
            text = source_text if rel == path else open(os.path.join(root, rel)).read()
            os.makedirs(os.path.dirname(os.path.join(t, rel)), exist_ok=True)
            open(os.path.join(t, rel), "w").write(text)
        menu = os.path.join(t, "Menu.swift")
        r = subprocess.run([sys.executable, os.path.join(HERE, "extract.py"), t, menu],
                           capture_output=True, text=True)
        if r.returncode != 0:
            return None, "extract failed: " + (r.stderr or r.stdout)
        main = os.path.join(t, "main.swift")
        shutil.copyfile(os.path.join(HERE, "main.swift"), main)
        exe = os.path.join(t, "check")
        r = subprocess.run(["swiftc", "-O", "-package-name", "sill", menu, main, "-o", exe],
                           capture_output=True, text=True)
        if r.returncode != 0:
            return None, "did not compile: " + (r.stdout + r.stderr)[:300]
        # Run from the mutated tree: the check reads the controller and the sender as text too.
        r = subprocess.run([exe], capture_output=True, text=True, timeout=120, cwd=t)
        return r.returncode, r.stdout + r.stderr


def main():
    root = sys.argv[1]
    caught = 0
    for name, path, old, new in MUTANTS:
        base = open(os.path.join(root, path)).read()
        count = base.count(old)
        if count != 1:
            print(f"NOT APPLIED {name}: pattern found {count} times", flush=True)
            continue
        code, out = build_and_run(root, path, base.replace(old, new))
        failed = [l[5:] for l in out.splitlines() if l.startswith("FAIL")]
        if code is None:
            print(f"DOES NOT COMPILE {name}: {out[:110]}", flush=True)
        elif code != 0:
            caught += 1
            print(f"caught {name}: {len(failed)} failing"
                  f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
        else:
            print(f"MISSED {name}: check still passes", flush=True)
    print(f"{caught} of {len(MUTANTS)} mutants caught")


main()
