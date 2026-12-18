"""One-behavior mutants of the production build-number allocator (scripts/next-build-number.py).

Each mutant is written into its own copy of a small repository tree under
.build/checks/build-number/mutants/mNN (never the file itself), and the build-number check
(main.py) must fail on every one.
usage: mutants.py ROOT   (ROOT is the Sill repository; the AppShare scripts are two levels up)"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
REPO = os.path.abspath(os.path.join(ROOT, "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", "build-number", "mutants")
ALLOCATOR = "scripts/next-build-number.py"
# What main.py reads from the tree above the allocator, unchanged in every mutant.
KEPT = [
    "scripts/build-mac-app.sh",
    "scripts/build-ipad.sh",
    "scripts/build-ipad-signed.sh",
    "scripts/stage-ipad-app.sh",
    "vendor/sill-android/app/build.gradle.kts",
]

MUTANTS = [
    # The floors and limits.
    ("the iPad floor drops one", 'FLOORS = {"mac": 42, "ipad": 18, "android": 139}',
     'FLOORS = {"mac": 42, "ipad": 17, "android": 139}'),
    ("the Mac floor rises one", 'FLOORS = {"mac": 42, "ipad": 18, "android": 139}',
     'FLOORS = {"mac": 43, "ipad": 18, "android": 139}'),
    ("the Android floor drops one", 'FLOORS = {"mac": 42, "ipad": 18, "android": 139}',
     'FLOORS = {"mac": 42, "ipad": 18, "android": 138}'),
    ("the iPad limit doubles", 'LIMITS = {"mac": 999_999_999, "ipad": 999_999_999, "android": 2_100_000_000}',
     'LIMITS = {"mac": 999_999_999, "ipad": 2_000_000_000, "android": 2_100_000_000}'),
    ("the limit itself is refused", "    if number > LIMITS[platform]:",
     "    if number >= LIMITS[platform]:"),
    # Which number comes next.
    ("the after number is not exclusive", "    number = max(FLOORS[platform], stored, after) + 1",
     "    number = max(FLOORS[platform], stored, after)"),
    ("the stored number is forgotten", '        stored = decimal(state.read_text().strip())',
     "        stored = 0"),
    ("a peek consumes a number",
     "        number = next_number(state, args.platform, after) if args.peek else reserve(state, args.platform, after)",
     "        number = reserve(state, args.platform, after)"),
    ("the counters share one file", '    state = state_dir / f"{args.platform}.txt"',
     '    state = state_dir / "counter.txt"'),
    ("the platform choice is dropped", '    parser.add_argument("platform", choices=FLOORS)',
     '    parser.add_argument("platform")'),
    # Reading a counter.
    ("a corrupt counter reads as zero",
     '        raise ValueError(f"expected a decimal build number, got {text!r}")',
     "        return 0"),
    ("the rejection sentence changes",
     '        raise ValueError(f"expected a decimal build number, got {text!r}")',
     '        raise ValueError(f"bad build number {text!r}")'),
    # The shared release number.
    ("the shared number is ignored", "    if shared is not None:", "    if False:"),
    ("the shared number is only the Mac's", "    if shared is not None:",
     '    if shared is not None and args.platform == "mac":'),
    ("the shared number keeps leading zeros", '    if not re.fullmatch(r"[1-9][0-9]{0,9}", text):',
     '    if not re.fullmatch(r"[0-9]{1,10}", text):'),
    ("the shared cap is the Android limit", "SHARED_MAX = 999_999_999",
     "SHARED_MAX = 2_100_000_000"),
    ("the shared range is not checked", "    if not 1 <= number <= SHARED_MAX:",
     "    if False:"),
    ("a shared number prints one less", "        print(number)\n        return",
     "        print(number - 1)\n        return"),
]

shutil.rmtree(OUT, ignore_errors=True)
caught = 0
for index, (name, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(REPO, ALLOCATOR)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    os.makedirs(os.path.join(folder, "scripts"), exist_ok=True)
    open(os.path.join(folder, ALLOCATOR), "w").write(source.replace(old, new, 1))
    for rel in KEPT:
        target = os.path.join(folder, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copy(os.path.join(REPO, rel), target)
    scratch = os.path.join(folder, "scratch")
    os.makedirs(scratch, exist_ok=True)
    run = subprocess.run(
        [sys.executable, os.path.join(HERE, "main.py"), os.path.join(folder, ALLOCATOR), scratch],
        capture_output=True, text=True)
    if run.returncode != 0:
        caught += 1
        lines = [line for line in (run.stdout + run.stderr).splitlines() if line.strip()]
        print(f"caught {label}: {(lines[-1] if lines else f'exit {run.returncode}')[:120]}", flush=True)
    else:
        print(f"MISSED {label}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
