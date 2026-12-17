#!/usr/bin/env python3
"""Exercise a paired, loopback-only scoped host before a share and across lock transitions."""
import json
import os
from pathlib import Path
import re
import runpy
import shlex
import ssl
import sys
import tempfile
import time


def wire_rows(path):
    if not path.exists():
        return []
    return [line.split("\t") for line in path.read_text().splitlines() if line and not line.startswith("#")]


def wait_for_list(path, expected, after=0):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        lists = [row[-1] for row in wire_rows(path) if len(row) > 4 and row[1] == "2"]
        if expected in lists[after:]:
            return lists.index(expected, after) + 1
        time.sleep(0.05)
    sys.exit(f"Missing {expected} in the scoped window lists: {lists}")

ROOT = Path(__file__).resolve().parents[1]
version = (ROOT / "VERSION").read_text().strip()
if len(sys.argv) != 2 or not ssl.HAS_TLSv1_3:
    sys.exit("Usage: use a TLS 1.3-capable Python and supply the path to the forked SillHost binary")
host_binary = Path(sys.argv[1]).resolve(strict=True)
os.umask(0o077)
with tempfile.TemporaryDirectory(prefix="appshare-waiting-", dir=Path.home() / "orca/tmp") as work:
    out = Path(work)
    wrapper = out / "scoped-fixture"
    wrapper.write_text("#!/bin/sh\nexec " + shlex.quote(str(host_binary)) + ' "$@" --scoped-fixture\n')
    wrapper.chmod(0o700)
    os.environ["MIC_HOST"] = str(wrapper)
    harness = runpy.run_path(str(ROOT / "vendor/sill/Scripts/mic-check/live.py"))
    lock = out / "lock"
    lock.write_text("0")
    host = harness["Host"](work, "waiting", env={"NSUnbufferedIO": "YES", "SILL_TEST_INPUT_LOG": "1",
                                                "SILL_TEST_LOCK_IGNORE_MAC": "1", "SILL_TEST_LOCKED_FILE": str(lock)},
                           sink=None)
    client = None
    try:
        ident = harness["paired"](host, work, "viewer")
        if not ident:
            sys.exit("Fixture pairing failed")
        wire = out / "wire" / "messages.tsv"
        reconnect = out / "locked-reconnect" / "messages.tsv"
        attempt = f"--hello={version},1"
        client = harness["client"](
            host, "waiting-viewer", 13, "--tls", "--device=viewer", "--pick=desktop@0.5",
            attempt, "--key=40@1", '--raw32={"text":"fixture"}@1.5', f"--dump={wire.parent}",
            identity=ident, background=True,
        )
        empty = 'windows=0 locked={} offConsole={} offConsoleView=0 active={{"none": {{}}}}'
        open_list, locked_list, off_console_list = (empty.format(*bits) for bits in [(0, 0), (1, 0), (1, 1)])
        first = wait_for_list(wire, open_list)
        lock.write_text("1")
        locked = wait_for_list(wire, locked_list, after=first)
        _, status = harness["client"](host, "locked-reconnect", 2, "--tls", attempt, "--key=41@0.5", f"--dump={reconnect.parent}",
                                       identity=ident)
        locked_rows = [row[-1] for row in wire_rows(reconnect) if row[1] == "2"]
        if status or not locked_rows or any(row != locked_list for row in locked_rows):
            sys.exit("A paired client reconnecting during lock must receive only locked window lists")
        pin = json.loads((Path(ident) / "mac.json").read_text())["fingerprint"]
        _, status = harness["client"](host, "locked-unpaired", 1, "--tls", "--expect-tls-fail", f"--pin={pin}",
                                       identity=out / "unpaired")
        if status:
            sys.exit("An unpaired identity was admitted while locked")
        lock.write_text("2")
        off_console = wait_for_list(wire, off_console_list, after=locked)
        lock.write_text("0")
        wait_for_list(wire, open_list, after=off_console)
        transcript = harness["finished"](client)
        if (client[0].returncode or "EOF from host" in transcript or "read failed" in transcript
                or not re.search(r"rtt=\s*[0-9.]+ms", transcript)):
            sys.exit("Paired viewer did not stay connected and exchange heartbeats")
        rows = wire_rows(wire)
        lists = [row for row in rows if row[1] == "2"]
        if not lists or any("windows=0 " not in row[-1] or 'active={"none": {}}' not in row[-1] for row in lists):
            sys.exit("Expected only empty window lists before local consent")
        # The dump omits heartbeats and idle ticks. Only the waiting list and signed host identity are expected.
        kinds = {int(row[1]) for row in rows}
        if kinds - {2, 18}:
            sys.exit(f"Unexpected message kinds before local consent: {sorted(kinds)}")
        if not any("Test input log:" in line for _, line in host.lines):
            sys.exit("Synthetic input recorder was not active")
        if any("Test input: " in line for _, line in host.lines):
            sys.exit("Input reached the synthetic injector before consent")
        print(f"PASS: AppShare {version} kept pinned TLS across lock and unlock, accepted a paired reconnect, "
              "refused an unpaired key, and exchanged no media, clipboard or input before a grant.")
    finally:
        if client is not None and client[0].poll() is None:
            client[0].terminate()
            client[0].wait()
        host.stop()
