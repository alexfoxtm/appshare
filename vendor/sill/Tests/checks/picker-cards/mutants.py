"""Each mutant of PickerCardModel.swift changes one behavior in its own copy of the source (under
.build/checks/picker-cards/mutants/, never the file itself); the picker-cards check (main.swift
here) must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
MODEL = "iOSClient/PickerCardModel.swift"
OUT = os.path.join(ROOT, ".build", "checks", "picker-cards", "mutants")

MUTANTS = [
    # The grid's refresh cadence.
    ("the refresh interval is five seconds",
     "static let refreshInterval: TimeInterval = 4",
     "static let refreshInterval: TimeInterval = 5"),
    ("a hidden grid refreshes",
     "guard visible, sceneActive else { return false }",
     "guard sceneActive else { return false }"),
    ("an inactive scene refreshes",
     "guard visible, sceneActive else { return false }",
     "guard visible else { return false }"),
    ("the first visible moment waits",
     "guard let last else { return true }",
     "guard let last else { return false }"),
    ("a refresh is due half a second early",
     "now.timeIntervalSince(last) + 0.05 >= refreshInterval",
     "now.timeIntervalSince(last) + 0.5 >= refreshInterval"),

    # The column counts.
    ("a large iPad is five columns",
     "if width >= 1200 { return 6 }",
     "if width >= 1300 { return 6 }"),
    ("an iPad is four columns",
     "if width >= 980 { return 5 }",
     "if width >= 980 { return 4 }"),
    ("a duo pane is three columns",
     "if width >= 740 { return 4 }",
     "if width >= 740 { return 3 }"),
    ("a phone is one column",
     "if width >= 340 { return 2 }",
     "if width >= 340 { return 1 }"),
    ("the narrowest pane has no column",
     "if width >= 340 { return 2 }\n        return 1",
     "if width >= 340 { return 2 }\n        return 0"),
    ("an iPad app list is two columns",
     "if width >= 980 { return 3 }",
     "if width >= 980 { return 2 }"),
    ("a wide app list is one column",
     "if width >= 740 { return 2 }",
     "if width >= 740 { return 1 }"),

    # What a picture key is made of.
    ("the picture key includes the changing id",
     '[app, title, kind ?? "", detail ?? "", bundleID ?? ""]',
     '[id, app, title, kind ?? "", detail ?? "", bundleID ?? ""]'),
    ("the picture key drops the app name",
     '[app, title, kind ?? "", detail ?? "", bundleID ?? ""]',
     '[title, kind ?? "", detail ?? "", bundleID ?? ""]'),
    ("the picture key drops the title",
     '[app, title, kind ?? "", detail ?? "", bundleID ?? ""]',
     '[app, kind ?? "", detail ?? "", bundleID ?? ""]'),
    ("the picture key drops the kind",
     '[app, title, kind ?? "", detail ?? "", bundleID ?? ""]',
     '[app, title, detail ?? "", bundleID ?? ""]'),
    ("the picture key drops the detail",
     '[app, title, kind ?? "", detail ?? "", bundleID ?? ""]',
     '[app, title, kind ?? "", bundleID ?? ""]'),
    ("the picture key drops the bundle id",
     '[app, title, kind ?? "", detail ?? "", bundleID ?? ""]',
     '[app, title, kind ?? "", detail ?? ""]'),

    # What each segment lists and groups.
    ("windows shows every running row",
     "items: running.filter(\\.isWindow)",
     "items: running"),
    ("apps drops All apps",
     "PickerCardSection(kind: .allApps, title: allAppsTitle, items: groupedApps(installed)),\n",
     ""),
    ("installed apps are not grouped",
     "items: groupedApps(installed)",
     "items: installed"),
    ("a grouped row counts every item",
     "row.windowCount = group.filter(\\.isWindow).count",
     "row.windowCount = group.count"),
    ("a grouped row keeps no icon",
     "            if row.iconPNG == nil {\n                row.iconPNG = group.lazy.compactMap(\\.iconPNG).first\n            }\n",
     ""),
    ("grouped apps sort descending",
     "return order == .orderedAscending",
     "return order == .orderedDescending"),
    ("same-name apps sort by id descending",
     "if order == .orderedSame { return $0.id < $1.id }",
     "if order == .orderedSame { return $0.id > $1.id }"),
    ("the reopen row joins the app group",
     '        if item.kind == "reopen" { return "reopen:\\(item.bundleID ?? item.app)" }\n',
     ""),

    # Which rows are cards.
    ("a missing thumbnail is a card",
     "if segment == .windows, isWindow, hasThumbnail { return .windowCard }",
     "if segment == .windows, isWindow { return .windowCard }"),
    ("an app with a thumbnail is a card",
     "if segment == .windows, isWindow, hasThumbnail { return .windowCard }",
     "if isWindow, hasThumbnail { return .windowCard }"),
    ("a non-window with a thumbnail is a card",
     "if segment == .windows, isWindow, hasThumbnail { return .windowCard }",
     "if segment == .windows, hasThumbnail { return .windowCard }"),

    # Markers, titles and details.
    ("a minimized window is hidden",
     'case "Minimized": return .minimized',
     'case "Minimized": return .hidden'),
    ("a hidden window has no marker",
     'case "Off-screen", "Hidden": return .hidden',
     'case "Off-screen": return .hidden'),
    ("an empty app name is empty",
     'return name.isEmpty ? "Mac App" : name',
     "return name"),
    ("an empty window title is empty",
     'return title.isEmpty ? "Untitled Window" : title',
     "return title"),
    ("a non-window row uses its title",
     "if segment == .apps || !item.isWindow {",
     "if segment == .apps {"),
    ("a reopen row loses its copy",
     'return item.kind == "reopen" ? "Closed · Open & share" : "Open & share"',
     'return "Open & share"'),
    ("one window says windows",
     'return item.windowCount == 1 ? "1 window" : "\\(item.windowCount) windows"',
     'return "\\(item.windowCount) windows"'),
    ("a virtual desktop is not named",
     'if item.virtualDesktop == 1 { parts.append("Virtual Desktop") }',
     ""),
    ("the window detail is added to the row",
     "var parts = [item.app]",
     "var parts = [item.app, item.detail ?? \"\"]"),
]

source = open(os.path.join(ROOT, MODEL)).read()
shutil.rmtree(OUT, ignore_errors=True)
caught = 0
for index, (name, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times")
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    os.makedirs(folder, exist_ok=True)
    open(os.path.join(folder, "PickerCardModel.swift"), "w").write(source.replace(old, new))
    shutil.copy(os.path.join(HERE, "main.swift"), os.path.join(folder, "main.swift"))
    build = subprocess.run(
        ["swiftc", "-O", os.path.join(folder, "PickerCardModel.swift"),
         os.path.join(folder, "main.swift"), "-o", os.path.join(folder, "check")],
        capture_output=True, text=True)
    if build.returncode != 0:
        first = build.stderr.strip().splitlines()[0] if build.stderr.strip() else ""
        print(f"DOES NOT COMPILE {label}: {first}")
        continue
    try:
        run = subprocess.run([os.path.join(folder, "check")], capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        caught += 1
        print(f"caught {label}: timed out")
        continue
    failures = [line for line in run.stdout.splitlines() if line.startswith("FAIL")]
    if run.returncode != 0:
        caught += 1
        first = failures[0][6:116] if failures else "no FAIL line"
        print(f"caught {label}: {len(failures)} failing, e.g. {first}")
    else:
        print(f"MISSED {label}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
