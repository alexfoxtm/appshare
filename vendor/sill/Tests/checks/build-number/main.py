import concurrent.futures
import os
from pathlib import Path
import subprocess
import sys
import tempfile


allocator, scratch = sys.argv[1:]

with tempfile.TemporaryDirectory(dir=scratch) as directory:
    state = Path(directory) / "counter"
    env = dict(os.environ, APPSHARE_BUILD_STATE_DIR=str(state))

    def invoke(platform, *args, check=True):
        return subprocess.run(
            [sys.executable, allocator, platform, *args],
            env=env, cwd=directory, text=True, capture_output=True, check=check,
        )

    assert invoke("ipad", "--peek").stdout.strip() == "19"
    assert not state.exists()
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as builders:
        numbers = list(builders.map(lambda _: int(invoke("ipad").stdout), range(16)))
    assert sorted(numbers) == list(range(19, 35)), numbers
    assert invoke("ipad", "--after", "40").stdout.strip() == "41"
    assert invoke("ipad").stdout.strip() == "42"
    assert invoke("mac").stdout.strip() == "43"
    assert invoke("android").stdout.strip() == "140"

    state_file = state / "mac.txt"
    state_file.write_text("corrupt\n")
    invalid = invoke("mac", check=False)
    assert invalid.returncode == 1 and "expected a decimal build number" in invalid.stderr, invalid
    assert state_file.read_text() == "corrupt\n"
    print("build-number: concurrent reservations and corrupt-state guard passed")
