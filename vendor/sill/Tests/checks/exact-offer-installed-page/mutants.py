"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/exact-offer-installed-page/mutants/, never the file itself); the
exact-offer-installed-page check must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "exact-offer-installed-page"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

PAGE = "Sources/SillHost/InstalledPickerSection.swift"
CATALOG = "Sources/SillHost/InstalledOfferCatalog.swift"

MUTANTS = [
    # The page InstalledPickerSection builds.
    ("a valid offer is refused", PAGE,
     "guard InstalledOfferCatalog.isOpaqueID(offer) else { return nil }",
     "guard !InstalledOfferCatalog.isOpaqueID(offer) else { return nil }"),
    ("the catalog is not named", PAGE,
     "catalog: WindowPickerState.installedCatalog)",
     "catalog: nil)"),
    ("the offer is not carried", PAGE,
     "return WindowPickerState(state: .ready, offer: offer, choices: rows,",
     "return WindowPickerState(state: .ready, offer: nil, choices: rows,"),
    ("the page is not ready", PAGE,
     "WindowPickerState(state: .ready, offer: offer",
     "WindowPickerState(state: .available, offer: offer"),
    ("the app column is the bundle id", PAGE,
     "app: app.name, title: app.name",
     "app: app.bundleID, title: app.name"),
    ("the title is the bundle id", PAGE,
     "app: app.name, title: app.name",
     "app: app.name, title: app.bundleID"),
    ("the row id is the bundle id", PAGE,
     "WindowPickerState.Choice(id: app.id, app: app.name, title: app.name,",
     "WindowPickerState.Choice(id: app.bundleID, app: app.name, title: app.name,"),
    ("a valid app id is skipped", PAGE,
     "guard InstalledOfferCatalog.isOpaqueID(app.id), seen.insert(app.id).inserted else { continue }",
     "guard !InstalledOfferCatalog.isOpaqueID(app.id), seen.insert(app.id).inserted else { continue }"),
    ("only one row is listed", PAGE,
     "guard rows.count < WindowPickerState.maxChoices * WindowPickerState.maxPages else { break }",
     "guard rows.count < 1 else { break }"),
    ("an icon format is advertised with no icons", PAGE,
     "icons: rows.contains { $0.iconPNG != nil } ? WindowPickerIcon.version : nil,",
     "icons: WindowPickerIcon.version,"),

    # What counts as an opaque id.
    ("the zero id is opaque", CATALOG,
     "id != zeroID && UUID(uuidString: id)?.uuidString.lowercased() == id",
     "UUID(uuidString: id)?.uuidString.lowercased() == id"),
    ("any UUID spelling is opaque", CATALOG,
     "id != zeroID && UUID(uuidString: id)?.uuidString.lowercased() == id",
     "id != zeroID && UUID(uuidString: id) != nil"),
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
