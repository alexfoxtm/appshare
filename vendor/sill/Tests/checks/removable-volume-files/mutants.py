"""Mutants of RemovableVolumesAccess.swift (upstream Sill's #491 rule): each changes it in one
place, is compiled with the check by build.sh and must make it fail. usage: mutants.py WORKTREE"""
import os, subprocess, sys, tempfile
WT = sys.argv[1]; HERE = os.path.dirname(os.path.abspath(__file__))
F = os.path.join(WT, "Sources/SillMenuBar/RemovableVolumesAccess.swift")
MUTANTS = [
    # TCC's preflight.
    ("no preflight read as not asked", "guard let preflight else { return .unknown }", "guard let preflight else { return .notAsked }"),
    ("no preflight read as allowed", "guard let preflight else { return .unknown }", "guard let preflight else { return .allowed }"),
    ("0 read as refused", "case 0: return .allowed", "case 0: return .denied"),
    ("1 read as allowed", "case 1: return .denied", "case 1: return .allowed"),
    ("1 read as not asked", "case 1: return .denied", "case 1: return .notAsked"),
    ("anything else read as refused", "default: return .notAsked", "default: return .denied"),
    ("anything else read as allowed", "default: return .notAsked", "default: return .allowed"),
    # The words.
    ("another title", 'static let title = "Removable Volumes"', 'static let title = "External Drives"'),
    ("three dots", 'static let openSettings = "Open System Settings…"', 'static let openSettings = "Open System Settings..."'),
    ("another not-asked word", 'static let notAsked = "Not asked yet"', 'static let notAsked = "Not allowed"'),
    # Another disk.
    ("any path on another disk", 'guard let path, path.hasPrefix("/Volumes/") else { return false }',
     "guard let path else { return false }"),
    ("/Volumes without its slash", 'guard let path, path.hasPrefix("/Volumes/") else { return false }',
     'guard let path, path.hasPrefix("/Volumes") else { return false }'),
    ("/Volumes/ itself on another disk", 'return !path.dropFirst("/Volumes/".count).isEmpty', "return true"),
    ("a contains test", 'guard let path, path.hasPrefix("/Volumes/") else { return false }',
     'guard let path, path.contains("/Volumes/") else { return false }'),
    # The files warning.
    ("warns whatever the answer", "guard access == .denied, onAnotherDisk(folderPath) else { return nil }",
     "guard onAnotherDisk(folderPath) else { return nil }"),
    ("warns whatever the folder", "guard access == .denied, onAnotherDisk(folderPath) else { return nil }",
     "guard access == .denied else { return nil }"),
    ("warns while not asked too", "guard access == .denied, onAnotherDisk(folderPath) else { return nil }",
     "guard access == .denied || access == .notAsked, onAnotherDisk(folderPath) else { return nil }"),
    ("never warns", "        return filesRefused\n", "        return nil\n"),
    ("the warning names no row", "Allow Removable Volumes in Settings › Permissions.", "Allow it in System Settings."),
    # The folder warning.
    ("a missing folder read as fine", "        guard usable else { return folderUnavailable }", "        guard true else { return folderUnavailable }"),
    ("a missing folder keeps the drive rule", "        guard usable else { return folderUnavailable }", "        guard usable else { return filesWarning(folderPath: folderPath, access: access) }"),
    ("the folder warning forgets the drive rule", "        return filesWarning(folderPath: folderPath, access: access)", "        return nil"),
    ("the folder warning always warns", "        guard usable else { return folderUnavailable }", "        return folderUnavailable"),
    ("an empty folder warns", "        guard let folderPath, !folderPath.isEmpty else { return nil }", "        guard let folderPath else { return nil }"),
    ("another missing-folder word", 'static let folderUnavailable = "This folder isn’t available now. Choose another folder for received files."', 'static let folderUnavailable = "This folder isn’t available now."'),
]
caught = 0
for name, old, new in MUTANTS:
    src = open(F).read()
    if src.count(old) != 1:
        print(f"{name}: NOT APPLIED (pattern found {src.count(old)} times)"); continue
    with tempfile.TemporaryDirectory() as t:
        mf = os.path.join(t, "RemovableVolumesAccess.swift"); open(mf, "w").write(src.replace(old, new, 1))
        exe = os.path.join(t, "c")
        subprocess.run([os.path.join(HERE, "build.sh"), WT, exe, mf], capture_output=True, text=True)
        if not os.path.exists(exe):
            print(f"{name}: did not compile (caught)"); caught += 1; continue
        r = subprocess.run([exe], capture_output=True, text=True, timeout=300)
        if r.returncode != 0:
            caught += 1
            failed = [l for l in r.stdout.splitlines() if l.startswith("FAIL")]
            print(f"{name}: caught ({failed[0][:100] if failed else f'exit {r.returncode}'})")
        else:
            print(f"{name}: NOT CAUGHT")
print(f"mutants caught: {caught} of {len(MUTANTS)}")
sys.exit(0 if caught == len(MUTANTS) else 1)
