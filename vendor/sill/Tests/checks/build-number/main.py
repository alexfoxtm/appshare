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
    env.pop("APPSHARE_BUILD_NUMBER", None)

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

    # A shared release number: the Mac, iOS and Android entry points all select it,
    # and no platform counter is consumed.
    shared_state = Path(directory) / "shared-counter"
    shared_env = dict(os.environ, APPSHARE_BUILD_STATE_DIR=str(shared_state))

    def invoke_shared(platform, value, *args, check=True):
        env_shared = dict(shared_env, APPSHARE_BUILD_NUMBER=value)
        return subprocess.run(
            [sys.executable, allocator, platform, *args],
            env=env_shared, cwd=directory, text=True, capture_output=True, check=check,
        )

    for platform in ("mac", "ipad", "android"):
        assert invoke_shared(platform, "250").stdout.strip() == "250"
        assert invoke_shared(platform, "250", "--peek").stdout.strip() == "250"
        assert invoke_shared(platform, "250", "--after", "999").stdout.strip() == "250"
    assert invoke_shared("android", "1").stdout.strip() == "1"
    assert invoke_shared("android", "999999999").stdout.strip() == "999999999"
    assert not shared_state.exists() or not any(shared_state.iterdir()), shared_state

    for value in ("", "0", "-1", "abc", "1.5", " 12", "12 ", "0250", "1000000000", "2100000000", "2100000001", "21000000000"):
        rejected = invoke_shared("mac", value, check=False)
        assert rejected.returncode == 1, (value, rejected)
        assert rejected.stdout == "", (value, rejected)
        assert "APPSHARE_BUILD_NUMBER" in rejected.stderr, (value, rejected)
    assert not shared_state.exists() or not any(shared_state.iterdir()), shared_state

    # Entry points: each one takes the build number from the allocator (the shared number
    # is resolved there), and the Android build still refuses -PversionCode. The Mac and
    # iOS scripts need Xcode to run, so this pins their selection path.
    root = Path(allocator).resolve().parent.parent
    mac = (root / "scripts" / "build-mac-app.sh").read_text()
    assert 'next-build-number.py" mac)' in mac, "build-mac-app.sh must take the number from the allocator"
    ipad_build = (root / "scripts" / "build-ipad.sh").read_text()
    assert 'next-build-number.py" ipad)' in ipad_build, "build-ipad.sh must take the number from the allocator"
    ipad_signed = (root / "scripts" / "build-ipad-signed.sh").read_text()
    assert ipad_signed.count('next-build-number.py" ipad') == 2, "build-ipad-signed.sh must take the number from the allocator"
    stage = (root / "scripts" / "stage-ipad-app.sh").read_text()
    assert 'next-build-number.py" ipad --after' in stage, "stage-ipad-app.sh must take the number from the allocator"
    gradle = (root / "vendor" / "sill-android" / "app" / "build.gradle.kts").read_text()
    assert 'add("android")' in gradle, "build.gradle.kts must take the versionCode from the allocator"
    assert 'providers.gradleProperty("versionCode")' in gradle and "Remove -PversionCode" in gradle
    # The Mac, iOS and Gradle entry points take the number from the allocator only. The stage
    # script reads the shared variable itself, only to validate it in the up-to-date fast path.
    for rel in ("scripts/build-mac-app.sh", "scripts/build-ipad.sh", "scripts/build-ipad-signed.sh",
                "vendor/sill-android/app/build.gradle.kts"):
        assert "APPSHARE_BUILD_NUMBER" not in (root / rel).read_text(), rel

    print("build-number: concurrent reservations, corrupt-state guard, shared release number and entry-point selection passed")
