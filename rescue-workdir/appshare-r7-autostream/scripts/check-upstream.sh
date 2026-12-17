#!/bin/bash
# Report available changes. Do not alter the checkout or install updates.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
python3 - "$root/UPSTREAMS.md" <<'PY'
from pathlib import Path
import re, subprocess, sys
rows = re.findall(r'^\| ([^|]+?) \| ([a-f0-9]{40}) \| \[[^\]]+\]\((https://github\.com/[^)]+)\)', Path(sys.argv[1]).read_text(), re.M)
if not rows: sys.exit('Missing reference revisions')
for component, base, remote in rows:
    line = subprocess.check_output(['git', 'ls-remote', '--exit-code', remote+'.git', 'HEAD'], text=True).strip()
    tip, ref = line.split()
    if ref != 'HEAD' or not re.fullmatch(r'[a-f0-9]{40}', tip): sys.exit('Invalid upstream response')
    print(f'{component}: ' + ('at recorded revision' if base == tip else f'{remote}/compare/{base}...{tip}'))
PY
