"""Does scripts/stage-ipad-app.sh's input list cover everything the iPad app is built from?

    python3 coverage.py REPO INPUT...      exit 1, naming each uncovered path, when it does not

What the build reads, found from the build's own files: every path outside iOSClient/ that
Sill.xcodeproj references (`path = ../…`), the local package (its Package.swift) and, for each
package product the project links, the folders of its targets and their dependencies (a binary
target is network/build.sh's output, so `network`), the project folder itself, and every `$src/…`
path the stage script reads from the export (but `vendor/sill`, the verifier's package, which is not
part of the IPA).
"""
import json, os, re, subprocess, sys

repo, inputs = os.path.abspath(sys.argv[1]), sys.argv[2:]
sill = os.path.join(repo, "vendor/sill")
ios = os.path.join(sill, "iOSClient")
pbx = open(os.path.join(ios, "Sill.xcodeproj/project.pbxproj")).read()
need = {"vendor/sill/iOSClient": "the project", "vendor/sill/Package.swift": "the local package's manifest"}

def rel(p):
    return os.path.relpath(os.path.normpath(p), repo)

for m in re.finditer(r'\b(path|relativePath) = ("?)(\.\.[^";]*)\2;', pbx):
    target = rel(os.path.join(ios, m.group(3)))
    if os.path.normpath(os.path.join(repo, target)) == sill:
        continue  # the local package: its manifest and products below
    if not os.path.exists(os.path.join(repo, target)):
        print(f"FAIL: Sill.xcodeproj references {m.group(3)} ({target}), which does not exist from iOSClient/")
        sys.exit(1)
    need[target] = "referenced by Sill.xcodeproj"

remote_refs = set(re.findall(r'\b([A-Fa-f0-9]+)\s*/\*[^\n]*\*/\s*=\s*\{\s*isa = XCRemoteSwiftPackageReference;', pbx))
products = set()
for dependency in re.findall(r'isa = XCSwiftPackageProductDependency;([^}]+)', pbx):
    product = re.search(r'productName = ([A-Za-z0-9_]+);', dependency)
    package = re.search(r'\bpackage = ([A-Fa-f0-9]+)\b', dependency)
    if not product:
        continue
    if package and package[1] in remote_refs:
        lockfile = "vendor/sill/iOSClient/Sill.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
        if not os.path.isfile(os.path.join(repo, lockfile)):
            print(f"FAIL: remote product {product[1]} is missing its package lockfile")
            sys.exit(1)
        need[lockfile] = "pins remote package products"
    else:
        products.add(product[1])
if not products:
    print("FAIL: Sill.xcodeproj links no package product (the parse is out of date)"); sys.exit(1)
dump = json.loads(subprocess.run(["swift", "package", "dump-package", "--package-path", sill],
                                 capture_output=True, text=True, check=True).stdout)
targets = {t["name"]: t for t in dump["targets"]}
byproduct = {p["name"]: p["targets"] for p in dump["products"]}
queue = [t for p in sorted(products) for t in byproduct[p]]
seen = set()
while queue:
    name = queue.pop()
    if name in seen: continue
    seen.add(name)
    t = targets[name]
    if t["type"] == "binary":
        need["network"] = f"builds the binary target {name}"
    else:
        need[rel(os.path.join(sill, t.get("path") or f"Sources/{name}"))] = f"package target {name}"
    for d in t["dependencies"]:
        queue.append(next(iter(d.values()))[0])

script = open(os.path.join(repo, "scripts/stage-ipad-app.sh")).read()
for p in re.findall(r'\$src/([A-Za-z0-9_./-]+)', script):
    p = p.rstrip("/")
    if p != "vendor/sill":
        need[p] = "read by the stage script"

def covered(path):
    return any(path == i or path.startswith(i.rstrip("/") + "/") for i in inputs)

bad = [f"{p} ({why})" for p, why in sorted(need.items()) if not covered(p)]
for b in bad:
    print(f"FAIL: the stage inputs do not cover {b}")
print(f"coverage: {len(need) - len(bad)} of {len(need)} build inputs covered: " + ", ".join(sorted(need)))
sys.exit(1 if bad else 0)
