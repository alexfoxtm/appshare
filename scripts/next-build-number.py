#!/usr/bin/env python3
"""Reserve the next AppShare build number across worktrees on this builder."""

import argparse
import fcntl
import os
from pathlib import Path
import plistlib
import re
import sys
import tempfile


# Last numbers assigned before the common allocator was introduced.
FLOORS = {"mac": 42, "ipad": 18, "android": 139}
LIMITS = {"mac": 999_999_999, "ipad": 999_999_999, "android": 2_100_000_000}


def decimal(text):
    if not re.fullmatch(r"[0-9]{1,10}", text):
        raise ValueError(f"expected a decimal build number, got {text!r}")
    return int(text)


# A shared release number is one integer for the Mac CFBundleVersion, the iOS
# CURRENT_PROJECT_VERSION and the Android versionCode. Unset: the platform counters.
# Capped at the Mac and iPad limit: the number must be valid on every platform.
SHARED_MAX = 999_999_999


def shared_number(text):
    if not re.fullmatch(r"[1-9][0-9]{0,9}", text):
        raise ValueError(f"expected a canonical decimal build number, got {text!r}")
    number = int(text)
    if not 1 <= number <= SHARED_MAX:
        raise ValueError(f"shared build number must be between 1 and {SHARED_MAX}, got {number}")
    return number


def existing_build(platform, application_support):
    """Carry forward an installed Mac or staged iPad version after migrating builders."""
    try:
        if platform == "mac" and sys.platform == "darwin":
            with Path("/Applications/AppShare.app/Contents/Info.plist").open("rb") as file:
                info = plistlib.load(file)
            if info.get("CFBundleIdentifier") == "dev.appshare.mac":
                return decimal(str(info["CFBundleVersion"]))
        elif platform == "ipad":
            stamp = application_support / "ios-developer" / "AppShare.ipa.stamp"
            for line in stamp.read_text().splitlines():
                if line.startswith("build="):
                    value = line.removeprefix("build=")
                    # Staging can replace an incomplete legacy stamp. The counter itself
                    # remains strict because falling back after corruption could reuse numbers.
                    return decimal(value) if re.fullmatch(r"[0-9]{1,10}", value) else 0
    except FileNotFoundError:
        pass
    return 0


def next_number(state, platform, after):
    try:
        stored = decimal(state.read_text().strip())
    except FileNotFoundError:
        stored = 0
    number = max(FLOORS[platform], stored, after) + 1
    if number > LIMITS[platform]:
        raise ValueError(f"{platform} build numbers are exhausted")
    return number


def reserve(state, platform, after):
    state.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with state.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        number = next_number(state, platform, after)
        with tempfile.NamedTemporaryFile(mode="w", dir=state.parent, delete=False) as file:
            temporary = Path(file.name)
            try:
                file.write(f"{number}\n")
                file.flush()
                os.fsync(file.fileno())
                os.replace(temporary, state)
            finally:
                temporary.unlink(missing_ok=True)
        return number


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=FLOORS)
    parser.add_argument("--after", type=decimal, default=0, help="highest build seen elsewhere")
    parser.add_argument("--peek", action="store_true", help="preview without consuming a number")
    args = parser.parse_args()

    shared = os.environ.get("APPSHARE_BUILD_NUMBER")
    if shared is not None:
        try:
            number = shared_number(shared)
        except ValueError as error:
            parser.exit(1, f"AppShare build number: APPSHARE_BUILD_NUMBER: {error}\n")
        print(number)
        return

    support = Path.home() / "Library" / "Application Support" / "AppShare"
    custom = os.environ.get("APPSHARE_BUILD_STATE_DIR")
    state_dir = Path(custom) if custom else support / "build-versions"
    if sys.platform != "darwin" and not custom:
        state_dir = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local" / "state")) / "appshare"
    state = state_dir / f"{args.platform}.txt"

    try:
        after = max(args.after, 0 if custom else existing_build(args.platform, support))
        number = next_number(state, args.platform, after) if args.peek else reserve(state, args.platform, after)
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"AppShare build number: {error}\n")
    print(number)


if __name__ == "__main__":
    main()
