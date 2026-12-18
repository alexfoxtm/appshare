"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/installed-picker-section/mutants/, never the file itself); the
installed-picker-section check must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "installed-picker-section"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

SECTION = "Sources/SillHost/InstalledPickerSection.swift"

MUTANTS = [
    # What the section is made for.
    ("a non-opaque offer id is accepted", SECTION,
     "        guard InstalledOfferCatalog.isOpaqueID(offer) else { return nil }",
     "        guard true else { return nil }"),
    ("the section is not ready", SECTION,
     "        return WindowPickerState(state: .ready, offer: offer, choices: rows,",
     "        return WindowPickerState(state: .available, offer: offer, choices: rows,"),
    ("the catalog is another one", SECTION,
     "                                 catalog: WindowPickerState.installedCatalog)",
     "                                 catalog: \"windows\")"),

    # How many rows, in what order.
    ("a section is capped at one page", SECTION,
     "            guard rows.count < WindowPickerState.maxChoices * WindowPickerState.maxPages else { break }",
     "            guard rows.count < WindowPickerState.maxChoices else { break }"),
    ("a section has no row cap", SECTION,
     "            guard rows.count < WindowPickerState.maxChoices * WindowPickerState.maxPages else { break }\n",
     ""),
    ("the rows are in reverse order", SECTION,
     "        for app in catalog.apps {",
     "        for app in catalog.apps.reversed() {"),

    # What a row says.
    ("a row's id is not lowercase", SECTION,
     "            rows.append(WindowPickerState.Choice(id: app.id, app: app.name, title: app.name,",
     "            rows.append(WindowPickerState.Choice(id: app.id.uppercased(), app: app.name, title: app.name,"),
    ("a row's app is the bundle id", SECTION,
     "            rows.append(WindowPickerState.Choice(id: app.id, app: app.name, title: app.name,",
     "            rows.append(WindowPickerState.Choice(id: app.id, app: app.bundleID, title: app.name,"),
    ("a row's title is the id", SECTION,
     "            rows.append(WindowPickerState.Choice(id: app.id, app: app.name, title: app.name,",
     "            rows.append(WindowPickerState.Choice(id: app.id, app: app.name, title: app.id,"),
    ("a row carries its bundle id", SECTION,
     "                                                iconPNG: icons[app.bundleID].flatMap(WindowPickerIcon.encode)))",
     "                                                iconPNG: icons[app.bundleID].flatMap(WindowPickerIcon.encode), bundleID: app.bundleID))"),

    # Icons.
    ("an icon is looked up by name", SECTION,
     "iconPNG: icons[app.bundleID].flatMap(WindowPickerIcon.encode)",
     "iconPNG: icons[app.name].flatMap(WindowPickerIcon.encode)"),
    ("any icon bytes ride a row", SECTION,
     "iconPNG: icons[app.bundleID].flatMap(WindowPickerIcon.encode)",
     "iconPNG: icons[app.bundleID].map { $0.base64EncodedString() }"),
    ("the icon format is always advertised", SECTION,
     "                                 icons: rows.contains { $0.iconPNG != nil } ? WindowPickerIcon.version : nil,",
     "                                 icons: WindowPickerIcon.version,"),
    ("the icon format is never advertised", SECTION,
     "                                 icons: rows.contains { $0.iconPNG != nil } ? WindowPickerIcon.version : nil,",
     "                                 icons: nil,"),
]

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
    code, out = module.run(exe)
    failed = [line[5:] for line in out.splitlines() if line.startswith("FAIL")]
    hit = code != 0
    caught += hit
    crash = f" (crashed: exit {code})" if code < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
