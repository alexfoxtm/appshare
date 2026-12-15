"""One-line mutants of the pop-up button's truncation; each must make the check
fail. Usage: mutants.py ROOT. Prints a caught/MISSED line per mutant and ends
with "N of M mutants caught", which run_mutants in common.sh reads.
"""
import glob
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = "Sources/SillMenuBar/AppSharePopUp.swift"

MUTANTS = [
    # Three dots instead of the ellipsis: the narrowed title no longer carries one.
    ("dots-for-ellipsis",
     'return String(characters.prefix(count - endingCount)) + "…" + String(characters.suffix(endingCount))',
     'return String(characters.prefix(count - endingCount)) + "..." + String(characters.suffix(endingCount))'),
    # Tail truncation instead of middle: the window's end is lost.
    ("tail-instead-of-middle",
     'return String(characters.prefix(count - endingCount)) + "…" + String(characters.suffix(endingCount))',
     'return String(characters.prefix(count)) + "…"'),
    # A one-character title is shortened to just "…".
    ("shorten-single-char",
     "guard !fits(title), title.count > 1 else { return title }",
     "guard !fits(title) else { return title }"),
    # Every truncation collapses to "…": no head or tail survives.
    ("always-ellipsis",
     "return shortened(low)",
     "return shortened(0)"),
    # An exact fit is treated as overflow: the boundary title is shortened.
    ("exact-fit-overflows",
     "(text as NSString).size(withAttributes: [.font: font]).width <= width",
     "(text as NSString).size(withAttributes: [.font: font]).width < width"),
]


def build_and_run(source_text):
    with tempfile.TemporaryDirectory() as t:
        src = os.path.join(t, "AppSharePopUp.swift")
        cls = os.path.join(t, "Class.swift")
        main = os.path.join(t, "main.swift")
        exe = os.path.join(t, "check")
        open(src, "w").write(source_text)
        r = subprocess.run([sys.executable, os.path.join(HERE, "extract.py"), src, cls],
                           capture_output=True, text=True)
        if r.returncode != 0:
            return None, "extract failed: " + (r.stderr or r.stdout)
        open(main, "w").write(open(os.path.join(HERE, "main.swift")).read())
        r = subprocess.run(["swiftc", "-O", cls, main, "-o", exe],
                           capture_output=True, text=True)
        if r.returncode != 0:
            return None, "did not compile: " + (r.stdout + r.stderr)[:300]
        r = subprocess.run([exe], capture_output=True, text=True, timeout=120)
        return r.returncode, r.stdout + r.stderr


def main():
    root = sys.argv[1]
    base = open(os.path.join(root, SRC)).read()
    caught = 0
    for name, old, new in MUTANTS:
        count = base.count(old)
        if count != 1:
            print(f"NOT APPLIED {name}: pattern found {count} times", flush=True)
            continue
        code, out = build_and_run(base.replace(old, new))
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
