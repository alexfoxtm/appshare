#!/usr/bin/env python3
"""Fail when installed patched dependencies differ from the lock."""
import re
import sys
from pathlib import Path

ENTRY = re.compile(r"^  ('[^']+'|[^:]+): ([0-9a-f]{64})$")

def patches(path):
    try:
        lines = path.resolve(strict=True).read_text().splitlines()
    except OSError as exc:
        raise ValueError(f"cannot read {path}: {exc.strerror}") from exc
    found = False
    entries = {}
    for line in lines:
        if line == "patchedDependencies:":
            found = True
            continue
        if not found:
            continue
        if not line.startswith(" "):
            break
        match = ENTRY.match(line)
        if not match:
            raise ValueError(f"unreadable patched dependency in {path}: {line.strip()}")
        entries[match.group(1).strip("'")] = match.group(2)
    if not entries:
        raise ValueError(f"no patched dependencies listed in {path}")
    return entries

def main():
    if len(sys.argv) != 3:
        raise SystemExit(f"usage: {sys.argv[0]} LOCKFILE INSTALLED_LOCKFILE")
    try:
        expected = patches(Path(sys.argv[1]))
        installed = patches(Path(sys.argv[2]))
    except ValueError as exc:
        raise SystemExit(f"AppShare Home patched dependencies rejected: {exc}\n")
    drift = [
        f"{name}: expected patch hash {expected.get(name, 'none')}, "
        f"installed {installed.get(name, 'none')}"
        for name in sorted(expected.keys() | installed.keys())
        if expected.get(name) != installed.get(name)
    ]
    if drift:
        print("AppShare Home patched dependencies do not match the lock:", file=sys.stderr)
        print("\n".join(f"  {line}" for line in drift), file=sys.stderr)
        print("Run a clean install before building.", file=sys.stderr)
        return 1
    return 0

if __name__ == "__main__":
    sys.exit(main())
