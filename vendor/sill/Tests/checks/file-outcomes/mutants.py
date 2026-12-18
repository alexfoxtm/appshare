"""Mutants of Send File's outcome in the native menu (StatusItemController.swift's MenuBuilder rows
and guards, StatusText.swift's shortName, FileTransferSender.swift's status and coordinator rules):
each copies the checked sources, applies one mutation, extracts and compiles the check against it,
and expects the check to fail.
usage: mutants.py WORKTREE"""
import os, shutil, subprocess, sys, tempfile

WT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
FILES = [
    "Sources/SillMenuBar/StatusItemController.swift",
    "Sources/SillMenuBar/StatusText.swift",
    "Sources/SillHost/FileTransferSender.swift",
    "Sources/SillHost/HostFileReceiver.swift",
]
MC = "Sources/SillMenuBar/StatusItemController.swift"
ST = "Sources/SillMenuBar/StatusText.swift"
FS = "Sources/SillHost/FileTransferSender.swift"

# (name, file, old, new[, replace all])
MUTANTS = [
    # The row each phase shows.
    ("a progress off by one", MC,
     "min(1, Double(sentBytes) / Double(totalBytes))", "min(1, Double(sentBytes) / Double(totalBytes + 1))"),
    ("waiting not said", MC, '"Waiting for acceptance"', '"Waiting for the device"'),
    ("a waiting row that can be clicked", MC,
     'title: "Waiting for acceptance",\n                                  subtitle: detail(fileName, recipientName), enabled: false',
     'title: "Waiting for acceptance",\n                                  subtitle: detail(fileName, recipientName), enabled: true'),
    ("a verification called Saved", MC, '"Transfer verified"', '"Saved"'),
    ("a failure not marked", MC,
     "subtitle: locked ? nil : message, enabled: false, attention: true",
     "subtitle: locked ? nil : message, enabled: false, attention: false"),
    ("a failure with another title", MC, '"Couldn’t Send the File"', '"Couldn’t send the file"'),
    ("a locked Mac naming the file", MC,
     'locked ? nil : "\\(name) · \\(StatusText.shortName(recipient))"',
     '"\\(name) · \\(StatusText.shortName(recipient))"'),
    ("a device name not shortened", ST,
     'let name = device.components(separatedBy: " (").first ?? device', "let name = device"),
    # What can be done with it.
    ("a Cancel for another transfer", MC, "action: .cancelFileTransfer(status.id)",
     "action: .cancelFileTransfer(UUID())"),
    ("a Dismiss for another transfer", MC, "action: .dismissFileTransfer(status.id, status.phase)",
     "action: .dismissFileTransfer(UUID(), status.phase)"),
    ("a Dismiss for another result", MC, "action: .dismissFileTransfer(status.id, status.phase)",
     'action: .dismissFileTransfer(status.id, .failed(fileName: "", message: ""))'),
    ("a Send File after the recipient left", MC,
     'if canSend { rows.append(MenuEntry(kind: .item, title: "Send File…", action: .sendFile)) }',
     'rows.append(MenuEntry(kind: .item, title: "Send File…", action: .sendFile))', True),
    ("a changed result dismissed unseen", MC,
     "!current.isActive && current.id == shown && current.phase == phase",
     "!current.isActive && current.id == shown"),
    ("an old result dismissing a new transfer", MC,
     "!current.isActive && current.id == shown && current.phase == phase",
     "!current.isActive && current.phase == phase"),
    ("an old Cancel stopping a new transfer", MC,
     "        current.isActive && current.id == shown\n    }",
     "        current.isActive\n    }"),
    ("a sending transfer not active", FS,
     "case .preparing, .waitingForAcceptance, .sending: return true",
     "case .preparing, .waitingForAcceptance, .sending: return false"),
    ("a failed transfer active", FS,
     "case .idle, .completed, .failed: return false",
     "case .idle, .completed, .failed: return true"),
    # The handler and the coordinator hold the rules.
    ("the menu not checking before dismissing", MC,
     "MenuBuilder.canDismiss(id, phase, current: current)", "true"),
    ("the menu not checking before cancelling", MC,
     "MenuBuilder.canCancel(id, current: current)", "true"),
    ("the coordinator dismissing a running transfer", FS,
     "guard !status.isActive else { return }", "guard true else { return }", True),
    ("the coordinator acting for another transfer", FS,
     "if let id, id != status.id { return }", "if false { return }", True),
    # The incoming rows keep their own tokens.
    ("an incoming save without its name", MC, 'title: "Saved \\(incoming.name)"', 'title: "Saved file"'),
    ("a Reveal for another transfer", MC, "action: .revealIncomingFile(incoming.token)",
     "action: .revealIncomingFile(UUID())"),
    ("an incoming Dismiss for another transfer", MC, "action: .dismissIncomingFile(incoming.token)",
     "action: .dismissIncomingFile(UUID())", True),
    ("an incoming Dismiss that clears the outgoing result", MC,
     'MenuEntry(kind: .item, title: "Dismiss", action: .dismissIncomingFile(incoming.token))',
     'MenuEntry(kind: .item, title: "Dismiss", action: .dismissFileTransfer(UUID(), .failed(fileName: "", message: "")))',
     True),
]

caught = 0
for mutant in MUTANTS:
    name, file, old, new = mutant[:4]
    replaceAll = len(mutant) > 4 and mutant[4]
    with tempfile.TemporaryDirectory() as t:
        for f in FILES:
            dst = os.path.join(t, f)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copyfile(os.path.join(WT, f), dst)
        path = os.path.join(t, file)
        text = open(path).read()
        count = text.count(old)
        if count == 0 or (count > 1 and not replaceAll):
            print(f"{name}: NOT APPLIED (pattern found {count} times)")
            continue
        open(path, "w").write(text.replace(old, new) if replaceAll else text.replace(old, new, 1))
        menu = os.path.join(t, "Menu.swift")
        c = subprocess.run([sys.executable, os.path.join(HERE, "extract.py"), t, menu],
                           capture_output=True, text=True)
        if c.returncode != 0:
            print(f"{name}: could not extract\n{c.stderr[:400]}")
            continue
        exe = os.path.join(t, "check")
        c = subprocess.run(["swiftc", "-O", "-package-name", "sill", menu,
                            os.path.join(HERE, "main.swift"), "-o", exe],
                           capture_output=True, text=True)
        if c.returncode != 0:
            print(f"{name}: did not compile\n{c.stderr[:400]}")
            continue
        try:
            r = subprocess.run([exe], capture_output=True, text=True, timeout=300, cwd=t)
            code, out = r.returncode, r.stdout
        except subprocess.TimeoutExpired:
            code, out = -1, "FAIL timed out"
        failed = [l for l in out.splitlines() if l.startswith("FAIL")]
        if code != 0:
            caught += 1
            print(f"{name}: caught ({failed[0][:100] if failed else f'exit status {code}'})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
