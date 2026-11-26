#!/usr/bin/env python3
"""Run simultaneous base/new loopback pairs for mobile qualification.

Build the two binaries first with build.sh and the same PACING_OUT.
Example: mobile-net.py --group rtt --output /path/to/runs
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import os
from pathlib import Path
import subprocess
import sys

HERE = Path(__file__).resolve().parent
LAN = "--rate-mbps none --delay-ms 0"
OK = "--rate-mbps 20 --delay-ms 80 --jitter-ms 20 --loss 0.01"
POOR = "--rate-mbps 5 --delay-ms 200 --jitter-ms 60 --loss 0.03"
BAD = "--rate-mbps 2 --delay-ms 300 --jitter-ms 100 --loss 0.05"
MOBILE = "--kf 562500 --delta 30000 --bitrate 15000000 --icons 91 --icon-bytes 5638"
VIEWER = "--reconnect --liveness-bytes"


@dataclass(frozen=True)
class Case:
    name: str
    seconds: int
    relay: str
    host: str = "--follow-targets"
    device: str = ""
    credit: bool = True


def catalog(name, relay, *, credit=True, delay=None, host="--idle-connect"):
    pick = "" if delay is None else f" --pick-on-list --pick-delay {delay}"
    return Case(name, 12, relay, host + " --thumbs 1", "--catalog-counts 1:91:1" + pick, credit)


GROUPS = {
    "matrix": [
        Case("lan", 40, LAN, "--home-paired --follow-targets"),
        Case("5g-ok", 40, OK), Case("5g-poor", 40, POOR), Case("bad", 40, BAD),
        Case("switch", 55, OK + " --blackhole-at 30"),
        Case("switch-1s", 55, OK + " --blackhole-at 30", device="--retry-delay 1"),
        Case("bg", 50, OK, device="--pause-read-at 15:15"),
    ],
    "rtt": [Case(f"high-rtt-{rate}m", 125, f"--rate-mbps {rate} --delay-ms 560") for rate in (2, 5)],
    "stalls": [Case(f"stall-{i}", 115, OK, device=f"--pause-read-at {at}:1.3")
               for i, at in enumerate((15.65, 15.0, 15.32), 1)],
    "collapse": [Case("collapse", 36, OK + " --rate-at 15:2")],
    "audio": [Case(f"{name}-audio", 40, relay, "--follow-targets --audio", "--audio")
              for name, relay in (("5g-ok", OK), ("bad", BAD))],
    "catalog": [
        *(catalog(f"{name}-{profile}-{mode}", relay, credit=credit, delay=delay)
          for profile, relay in (("5g-ok", OK), ("bad", BAD))
          for mode, credit in (("credit", True), ("legacy", False))
          for name, delay in (("idle-pick", 0), ("late2", 2), ("late3", 3), ("no-pick", None))),
        catalog("late2-5g-poor-credit", POOR, delay=2),
        catalog("no-pick-5g-poor-credit", POOR),
        *(catalog(f"early{tenths}-80ms-2m-{mode}", "--rate-mbps 2 --delay-ms 80",
                  credit=credit, delay=tenths / 10)
          for mode, credit in (("credit", True), ("legacy", False)) for tenths in (10, 12)),
        *(catalog(f"no-pick-lan-{mode}", LAN, credit=credit, host="--idle-connect --home-paired")
          for mode, credit in (("credit", True), ("legacy", False))),
        *(catalog(f"stopped-{profile}", relay, host="--stopped-catalog")
          for profile, relay in (("lan", LAN), ("5g-ok", OK), ("bad", BAD))),
        catalog("volume-idle", OK, delay=0, host="--idle-connect --volume-catalog"),
        catalog("volume-streaming", OK, host="--volume-catalog"),
    ],
}


def launch_args(case):
    """Host arguments ahead of the relay. The harness keeps the first --kf.

    MOBILE carries the 562500-byte keyframe the other groups use. A case that
    sets --kf, such as the compact-2x row with an 8 KB keyframe, has to win.
    """
    mobile = MOBILE.split()
    host = case.host.split()
    if "--kf" in host:
        while "--kf" in mobile:
            index = mobile.index("--kf")
            del mobile[index:index + 2]
    return [*mobile, *host]


def replay(case, seed, side, output):
    name = f"{case.name}-{seed}-{side}"
    if not os.environ.get("PACING_QUIET"):
        print("start", name, flush=True)
    env = {**os.environ, "PACING_RUNS": str(output),
           "DOOR": "Home" if "--home-paired" in case.host else "Remote"}
    with (output / f"{name}.run.txt").open("w") as log:
        subprocess.run([sys.executable, str(HERE / "run.py"), name, side, str(case.seconds),
                        *launch_args(case), "--", *case.relay.split(), "--seed", str(seed),
                        "--", *VIEWER.split(), *(["--viewer-credit"] if case.credit else []), *case.device.split()],
                       env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    viewer = (output / f"{name}.device.txt").read_text()
    if "closed (done)" not in viewer or (case.name.startswith("switch") and "connected 2" not in viewer):
        raise RuntimeError(f"incomplete viewer: {name}")
    if not os.environ.get("PACING_QUIET"):
        print("done ", name, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--group", choices=GROUPS, action="append")
    parser.add_argument("--case", action="append", help="limit the selected groups to these case names")
    parser.add_argument("--seed", type=int, action="append")
    parser.add_argument("--jobs", type=int, default=1, help="number of simultaneous base/new pairs")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    cases = [case for group in args.group or GROUPS for case in GROUPS[group]
             if not args.case or case.name in args.case]
    if not cases:
        parser.error("no matching cases")
    with ThreadPoolExecutor(max_workers=args.jobs) as pairs, ThreadPoolExecutor(max_workers=2 * args.jobs) as sides:
        def pair(case, seed):
            jobs = [sides.submit(replay, case, seed, side, output) for side in ("base", "new")]
            for job in jobs:
                job.result()

        for job in [pairs.submit(pair, case, seed) for case in cases for seed in args.seed or [1, 2]]:
            job.result()


if __name__ == "__main__":
    main()
