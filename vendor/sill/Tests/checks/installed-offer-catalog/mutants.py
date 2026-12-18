"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/installed-offer-catalog/mutants/, never the file itself); the
installed-offer-catalog check must fail on every one.
usage: mutants.py ROOT"""
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "installed-offer-catalog"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

CATALOG = "Sources/SillHost/InstalledOfferCatalog.swift"
APPS = "Sources/SillHost/InstalledApps.swift"

MUTANTS = [
    # Which apps are listed.
    ("every found app is listed, not just user-facing ones", CATALOG,
     "        for app in Self.userFacing(found, ownBundleID: ownBundleID, ownBundlePath: ownBundlePath) {",
     "        for app in found {"),
    ("Sill itself is listed", CATALOG,
     "            guard !id.isEmpty, id != own, path != ownPath,",
     "            guard !id.isEmpty, path != ownPath,"),
    ("a helper is offered beside its app", CATALOG,
     "            return !ids.contains { $0 != id && id.hasPrefix($0 + \".\") }",
     "            return true"),
    ("a background-only app is listed", CATALOG,
     "                  !plistBool(info[\"LSBackgroundOnly\"]),        // a daemon or an agent with no UI\n",
     ""),
    ("a menu-bar agent is listed", CATALOG,
     "                  !plistBool(info[\"LSUIElement\"]),              // a helper, a service, a menu-bar agent\n",
     ""),
    ("an XPC service is listed", CATALOG,
     "                  info[\"XPCService\"] == nil,\n",
     ""),

    # How ids are made and kept.
    ("an id is not lowercased", CATALOG,
     "            let id = makeID().lowercased()",
     "            let id = makeID()"),
    ("two apps named by one id keep the first", CATALOG,
     "                repeated.insert(id)\n",
     ""),
    ("a repeated id stays in the rows", CATALOG,
     "        apps = listed.filter { !repeated.contains($0.id) }",
     "        apps = listed"),
    ("a repeated id keeps its row", CATALOG,
     "                rows[id] = nil\n",
     ""),

    # What resolve answers.
    ("a listed id resolves to nothing", CATALOG,
     "        return app",
     "        return nil"),
    ("a repeated id resolves again", CATALOG,
     "        guard let app = byID[id], !spent.contains(id),",
     "        guard let app = byID[id],"),
    ("a resolved id is not spent", CATALOG,
     "        spent.insert(id)\n",
     ""),
    ("an id is not re-verified before it resolves", CATALOG,
     "              InstalledApps.launchURL(for: app.path, bundleID: app.bundleID) != nil else { return nil }",
     "              true else { return nil }"),
    ("a bundle's identity is not re-verified", APPS,
     "        guard let info = try? NSDictionary(contentsOf: plist, error: ()),\n"
     "              info[\"CFBundleIdentifier\"] as? String == bundleID else { return nil }",
     "        guard (try? NSDictionary(contentsOf: plist, error: ())) != nil else { return nil }"),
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
