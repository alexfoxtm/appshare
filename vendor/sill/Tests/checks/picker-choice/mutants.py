"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/picker-choice/mutants/, never the file itself); the picker-choice check must
fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = "picker-choice"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

MAC = "Sources/SillMenuBar/ScopedShareWindow.swift"
FILE = "Sources/SillMenuBar/SendFileWindow.swift"

MUTANTS = [
    # PickerRetention: the exact choice across a refresh.
    ("a still-present choice is replaced by the first", MAC,
     r"        if let current, choices.contains(current) { return current }",
     r"        if let current, choices.contains(current) { return choices[0] }"),
    ("a first look replaces a vanished choice", MAC,
     r"        guard firstLook, current == nil, choices.count == 1 else { return nil }",
     r"        guard firstLook, choices.count == 1 else { return nil }"),
    ("the first look selects nothing", MAC,
     r"        return choices[0]",
     r"        return nil"),
    ("a later look preselects a sole choice", MAC,
     r"        guard firstLook, current == nil, choices.count == 1 else { return nil }",
     r"        guard current == nil, choices.count == 1 else { return nil }"),
    ("a multi-device first look preselects the first", MAC,
     r"        guard firstLook, current == nil, choices.count == 1 else { return nil }",
     r"        guard firstLook, current == nil, !choices.isEmpty else { return nil }"),
    ("a later look hands a vanished choice to another sole device", MAC,
     r"        guard firstLook, current == nil, choices.count == 1 else { return nil }",
     r"        guard choices.count == 1 else { return nil }"),

    # ScopedShareGrants: what a destination change drops.
    ("losing a destination drops pointer control", MAC,
     '    mutating func resetOptional() {\n        terminal = false',
     '    mutating func resetOptional() {\n        pointer = false\n        terminal = false'),
    ("a lost destination keeps terminal", MAC,
     '        terminal = false\n',
     ''),
    ("a lost destination keeps clipboard", MAC,
     '        clipboard = false\n',
     ''),
    ("a lost destination keeps microphone", MAC,
     '        microphone = false\n',
     ''),
    ("a lost destination keeps default input", MAC,
     '        defaultInput = false\n',
     ''),
    ("a lost destination keeps app audio", MAC,
     '        appAudio = false\n',
     ''),

    # WindowChoiceLabels: titles and collision labels.
    ("a blank title is kept blank", MAC,
     r'        title.isEmpty ? "Untitled Window" : title',
     r'        title'),
    ("a non-blank title reads Untitled Window", MAC,
     r'        title.isEmpty ? "Untitled Window" : title',
     r'        title.isEmpty ? title : "Untitled Window"'),
    ("every window counts as a collision", MAC,
     r'            let collision = counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] > 1',
     r'            let collision = counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] > 0'),
    ("only three or more matching windows collide", MAC,
     r'            let collision = counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] > 1',
     r'            let collision = counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] > 2'),
    ("the title omits the app", MAC,
     r'            var title = "\(entry.window.app) — \(entry.title)"',
     r'            var title = "\(entry.title)"'),
    ("the title omits the window's title", MAC,
     r'            var title = "\(entry.window.app) — \(entry.title)"',
     r'            var title = "\(entry.window.app)"'),
    ("the app is ignored when counting collisions", MAC,
     [r'        for entry in named { counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] += 1 }',
      r'            let collision = counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] > 1'],
     [r'        for entry in named { counts["\(entry.title)", default: 0] += 1 }',
      r'            let collision = counts["\(entry.title)", default: 0] > 1']),
    ("the title is ignored when counting collisions", MAC,
     [r'        for entry in named { counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] += 1 }',
      r'            let collision = counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] > 1'],
     [r'        for entry in named { counts["\(entry.window.app)", default: 0] += 1 }',
      r'            let collision = counts["\(entry.window.app)", default: 0] > 1']),
    ("an unknown size is shown as zero", MAC,
     r'                if entry.window.width > 0, entry.window.height > 0 {',
     r'                if entry.window.width >= 0, entry.window.height >= 0 {'),
    ("the width alone decides the size", MAC,
     r'                if entry.window.width > 0, entry.window.height > 0 {',
     r'                if entry.window.width > 0 {'),
    ("the height alone decides the size", MAC,
     r'                if entry.window.width > 0, entry.window.height > 0 {',
     r'                if entry.window.height > 0 {'),
    ("the size uses an x", MAC,
     r'                    title += " · \(entry.window.width)×\(entry.window.height)"',
     r'                    title += " · \(entry.window.width)x\(entry.window.height)"'),
    ("a unique window also shows its size", MAC,
     r'''            if collision {
                if entry.window.width > 0, entry.window.height > 0 {
                    title += " · \(entry.window.width)×\(entry.window.height)"
                }
                title += " (#\(entry.window.id))"
            }''',
     r'''            if entry.window.width > 0, entry.window.height > 0 {
                title += " · \(entry.window.width)×\(entry.window.height)"
            }
            if collision {
                title += " (#\(entry.window.id))"
            }'''),
    ("the collision label drops its window number", MAC,
     '                title += " (#\\(entry.window.id))"\n',
     ''),
    ("the collision number is off by one", MAC,
     r'                title += " (#\(entry.window.id))"',
     r'                title += " (#\(entry.window.id + 1))"'),
    ("the collision number follows the catalog order", MAC,
     ['        for entry in named {\n            let collision',
      r'                title += " (#\(entry.window.id))"'],
     ['        for (offset, entry) in named.enumerated() {\n            let collision',
      r'                title += " (#\(offset + 1))"']),
    ("every label is ambiguous", MAC,
     r'            labels[entry.window.id] = Label(title: title, ambiguous: collision)',
     r'            labels[entry.window.id] = Label(title: title, ambiguous: true)'),
    ("no label is ambiguous", MAC,
     r'            labels[entry.window.id] = Label(title: title, ambiguous: collision)',
     r'            labels[entry.window.id] = Label(title: title, ambiguous: false)'),
    ("labels are stored under the next id", MAC,
     r'            labels[entry.window.id] = Label(title: title, ambiguous: collision)',
     r'            labels[entry.window.id + 1] = Label(title: title, ambiguous: collision)'),

    # The two views' wiring read by the failure case.
    ("Share Window refresh drops its recipient rule", MAC,
     r'        let kept = PickerRetention.retained(recipientID, choices: recipients.map(\.id), firstLook: firstLook)',
     r'        let kept = PickerRetention.retained(nil, choices: recipients.map(\.id), firstLook: firstLook)'),
    ("Share Window refresh drops its window rule", MAC,
     r'        windowID = PickerRetention.retained(windowID, choices: windows.map(\.id), firstLook: false)',
     r'        windowID = PickerRetention.retained(nil, choices: windows.map(\.id), firstLook: false)'),
    ("a deliberate recipient change keeps optional grants", MAC,
     '            guard picked != recipientID else { return }\n            grants.resetOptional()',
     '            guard picked != recipientID else { return }'),
    ("a refreshed-away recipient keeps optional grants", MAC,
     '        if kept != recipientID {\n            grants.resetOptional()',
     '        if kept != recipientID {'),
    ("Send File drops its recipient rule", FILE,
     r'        selectedID = PickerRetention.retained(selectedID, choices: recipients.map(\.id), firstLook: firstLook)',
     r'        selectedID = PickerRetention.retained(nil, choices: recipients.map(\.id), firstLook: firstLook)'),
    ("Send File drops the detail at Send", FILE,
     r'            : "Choose a file (up to 100 MB) to send to \(name) (\(detail))."',
     r'            : "Choose a file (up to 100 MB) to send to \(name)."'),

    # ScopedShareAvailability: when Share Window is ready and what it says.
    ("ready ignores whether a window is chosen", MAC,
     r'        window && recipient && !sharing',
     r'        recipient && !sharing'),
    ("ready ignores whether a device is chosen", MAC,
     r'        window && recipient && !sharing',
     r'        window && !sharing'),
    ("ready ignores a live share", MAC,
     r'        window && recipient && !sharing',
     r'        window && recipient'),
    ("ready requires a live share", MAC,
     r'        window && recipient && !sharing',
     r'        window && recipient && sharing'),
    ("warning ignores a live share", MAC,
     r'        sharing ? alreadySharing : failure',
     r'        failure'),
    ("warning ignores an ordinary failure", MAC,
     r'        sharing ? alreadySharing : failure',
     r'        sharing ? alreadySharing : nil'),
    ("warning always says a share is already live", MAC,
     r'        sharing ? alreadySharing : failure',
     r'        alreadySharing'),
    ("refusal keeps an earlier note during a live share", MAC,
     r'        sharing ? nil : (lastNote ?? unavailable)',
     r'        sharing ? lastNote : (lastNote ?? unavailable)'),
    ("refusal says unavailable during a live share", MAC,
     r'        sharing ? nil : (lastNote ?? unavailable)',
     r'        sharing ? unavailable : (lastNote ?? unavailable)'),
    ("refusal drops an ordinary failure's note", MAC,
     r'        sharing ? nil : (lastNote ?? unavailable)',
     r'        sharing ? nil : unavailable'),
    ("refusal drops the generic fallback", MAC,
     r'        sharing ? nil : (lastNote ?? unavailable)',
     r'        sharing ? nil : lastNote'),
    ("refusal ignores a live share", MAC,
     r'        sharing ? nil : (lastNote ?? unavailable)',
     r'        lastNote ?? unavailable'),
    ("the already-sharing warning omits that a share is running", MAC,
     r'    static let alreadySharing = "A share is already running. Stop it from the menu bar’s Stop Sharing, then try again."',
     r'    static let alreadySharing = "A share is active. Stop it from the menu bar’s Stop Sharing, then try again."'),
    ("the already-sharing warning omits how to stop it", MAC,
     r'    static let alreadySharing = "A share is already running. Stop it from the menu bar’s Stop Sharing, then try again."',
     r'    static let alreadySharing = "A share is already running. Try again later."'),
]

shutil.rmtree(OUT, ignore_errors=True)
caught = 0
mac = open(os.path.join(ROOT, MAC)).read()
file = open(os.path.join(ROOT, FILE)).read()
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    original = mac if rel == MAC else file
    edits = list(zip(old, new)) if isinstance(old, list) else [(old, new)]
    counts = [original.count(o) for o, _ in edits]
    if any(count != 1 for count in counts):
        print(f"NOT APPLIED {label}: patterns found {counts} times", flush=True)
        continue
    mutated = original
    for o, n in edits:
        mutated = mutated.replace(o, n)
    folder = os.path.join(OUT, f"m{index:02d}")
    os.makedirs(os.path.join(folder, "Sources", "SillMenuBar"), exist_ok=True)
    for path, text in ((MAC, mutated if rel == MAC else mac),
                       (FILE, mutated if rel == FILE else file)):
        open(os.path.join(folder, path), "w").write(text)
    selection = os.path.join(folder, "Selection.swift")
    extracted = subprocess.run(
        [sys.executable, os.path.join(HERE, "extract.py"),
         os.path.join(folder, MAC), selection],
        capture_output=True, text=True)
    if extracted.returncode != 0:
        first = (extracted.stderr or extracted.stdout).strip().splitlines()
        print(f"DOES NOT COMPILE {label}: extract failed: {first[0] if first else ''}", flush=True)
        continue
    main_swift = os.path.join(folder, "main.swift")
    shutil.copyfile(os.path.join(HERE, "main.swift"), main_swift)
    exe = os.path.join(folder, "check")
    build = subprocess.run(["swiftc", "-O", selection, main_swift, "-o", exe],
                           capture_output=True, text=True)
    if build.returncode != 0:
        first = build.stderr.strip().splitlines()
        print(f"DOES NOT COMPILE {label}: {first[0][:300] if first else ''}", flush=True)
        continue
    try:
        run = subprocess.run([exe], cwd=folder, capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        caught += 1
        print(f"caught {label}: timed out", flush=True)
        continue
    failed = [line[5:] for line in run.stdout.splitlines() if line.startswith("FAIL")]
    hit = run.returncode != 0
    caught += hit
    crash = f" (crashed: exit {run.returncode})" if run.returncode < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
