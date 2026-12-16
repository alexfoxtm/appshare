#!/usr/bin/env python3
# Each mutant changes AutoStreamPolicy.swift or StreamRate.swift in one place (in a copy under
# .build/checks/mirror-encoder-limits/, never the file itself); the check must fail on every one.
import os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.abspath(os.path.join(here, '..', '..', '..'))
out = os.path.join(root, '.build', 'checks', 'mirror-encoder-limits')
files = ['AutoStreamPolicy.swift', 'StreamRate.swift']
sources = {f: open(os.path.join(root, 'Sources', 'SillHost', f)).read() for f in files}
mutants = [
    ('AutoStreamPolicy.swift', "the first edge at 1920", "static let initialLongEdge = 1280", "static let initialLongEdge = 1920"),
    ('AutoStreamPolicy.swift', "the raised edge at 2560", "static let raisedLongEdge = 1920", "static let raisedLongEdge = 2560"),
    ('AutoStreamPolicy.swift', "the start at 60", "static let startFPS = 30", "static let startFPS = 60"),
    ('AutoStreamPolicy.swift', "pressure falls to 30", "static let pressuredFPS = 24", "static let pressuredFPS = 30"),
    ('AutoStreamPolicy.swift', "a fall only after 5 seconds", "static let fallAfter = 3", "static let fallAfter = 5"),
    ('AutoStreamPolicy.swift', "the edge raised after 8 good seconds", "static let raiseLongEdgeAfter = 20", "static let raiseLongEdgeAfter = 8"),
    ('AutoStreamPolicy.swift', "an Auto edge at home too", "? (remote ? longEdgeLevel : nil)", "? longEdgeLevel"),
    ('StreamRate.swift', "a budget of 400 MP/s", "static let hardwareBudget: Double = 520_000_000", "static let hardwareBudget: Double = 400_000_000"),
]
caught = 0; ok = True
for i, (file, name, old, new) in enumerate(mutants, 1):
    count = sources[file].count(old)
    if count != 1:
        print(f"M{i:02} BAD      {name}: the text to change is found {count} times"); ok = False; continue
    d = os.path.join(out, f"m{i:02}"); os.makedirs(d, exist_ok=True)
    paths = []
    for f in files:
        text = sources[f].replace(old, new) if f == file else sources[f]
        path = os.path.join(d, f)
        open(path, 'w').write(text)
        paths.append(path)
    b = subprocess.run(['swiftc', '-O', os.path.join(root, 'Sources', 'SillHost', 'FramePacing.swift'),
                        os.path.join(root, 'Sources', 'SillHost', 'MirrorPressure.swift'),
                        *paths, os.path.join(out, 'HEVCSizing.swift'),
                        os.path.join(here, 'main.swift'), '-o', os.path.join(d, 'check')],
                       capture_output=True, text=True)
    if b.returncode != 0:
        print(f"M{i:02} NOBUILD  {name}"); ok = False; continue
    r = subprocess.run([os.path.join(d, 'check')], capture_output=True, text=True, timeout=60)
    if r.returncode != 0:
        caught += 1; print(f"M{i:02} CAUGHT   {name}")
    else:
        ok = False; print(f"M{i:02} MISSED   {name}")
print(f"{caught} of {len(mutants)} mutants caught")
sys.exit(0 if ok and caught == len(mutants) else 1)
