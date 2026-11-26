#!/usr/bin/env python3
"""Opt-in long-RTT up-step qualification. Too slow for Tests/checks/run-all.sh.

The live rows drive the pacing loopback harness (host, bottleneck, device) at a
chosen rate and RTT, the same path as Scripts/pacing/mobile-net.py. Each row is
paired with a base build. Harness compiles go through nice. The timed runs do not.

Usage, from vendor/sill:

  python3 Scripts/pacing/upstep-sweep.py --self-test
  python3 Scripts/pacing/upstep-sweep.py --out DIR [--base REV|PATH] [--seed N]
      [--rows NAME,NAME] [--seconds N] [--pacing-out DIR] [--skip-build]

--base defaults to 0646a7e1. Pass a git revision to build that side, or a path
to a Harness binary or a side directory that already contains
.build/release/Harness. The candidate is the working tree, built as "new",
unless --candidate is a Harness path or a side directory.

Rows use 560 ms RTT unless the name says otherwise. The link is the ratio times
the stable rung. Compact is 0.25 Mbit/s (compact-1.1x, compact-1.3x,
compact-1.55x, compact-2x, compact-4x). The 1.25 Mbit/s rung is the same ratios
under rung125-. link-2m-800 is 2 Mbit/s at 800 ms.

A row fails when any of these is false.

  A trial is allowed only while the row's RTT (the shaped delay) is 360–575 ms,
  the band in AwayVideoQuality (rtt floor at least 360 ms, and at most
  longestTrialFloor, 575 ms). A trial outside that band is "trial-outside-band".
  link-2m-800 is 800 ms. With no trial it passes as "excluded band".
  Inside the band, a link at least 2× its stable rung has to start a trial.
  None there is "no-trial-at-2x". Below 2×, a row that never starts a trial
  passes the peak gate: there is no overshoot to judge.

  A rolled-back trial: peak frame age in that trial <= base median + 370 ms.
  Inside its window only (1 s before the pulse through 3 s after it ends):
  0 stale drops, 0 recovery keyframes, and no downstep below that trial's
  stable rung.
  No rolled-back trial (none started, or commits only): those three are counted
  over the whole run and compared with base on the same row. The 0.3–0.65
  Mbit/s rows are stale on base as well, because the harness's 50 KB keyframes
  keep asking for a fresh picture. The excess there is recovery keyframes, and
  it sits through the run, so the count starts at the first sample.
  new stale drops <= base stale drops. Every saved pair is 0/0, so the
  allowance is 0.
  new recovery keyframes <= base + 15. +15 is the largest new−base on those
  stale rows (compact-1.55x, 259 against 244) and it also covers one
  post-commit keyframe (8–13 on the clean rows).
  new downsteps <= base downsteps. A downstep is a rung target below the
  highest rung seen so far, which catches a committed promotion that later
  falls back. The saved no-failure rows have none on either side, so the
  allowance is 0.
  median frame age <= base median + 15 ms, on every row.

The trials column is committed/rolled-back/inconclusive. An unfinished pulse
counts as inconclusive, and as not rolled back.

Stale drops are host net.dropped counts plus device "discarded stale frame"
lines. Recovery keyframes are host net.waitKey counts.

The script prints one table and exits non-zero if any row misses.
On a row with no rolled-back trial the stale, recovery and below columns are
new/base over the whole run. On a row with a rollback they are that window,
judged against zero.

--self-test parses fixtures/upstep-2m-560, a trimmed real 2 Mbit/s 560 ms
trace, and checks the gate arithmetic. It does not build or open a socket.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import importlib.util
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys

HERE = Path(__file__).resolve().parent
SILL = HERE.parent.parent
FIXTURE = HERE / "fixtures" / "upstep-2m-560"
RUNGS = {250_000, 650_000, 1_250_000, 2_500_000, 5_000_000, 9_000_000, 15_000_000}
CLOCK = r"(\d\d:\d\d:\d\d\.\d+)"
PEAK_SLACK_MS = 370
MEDIAN_SLACK_MS = 15
TRIAL_PAD = (1, 3)
# Item A's trial band: rtt floor >= 360 ms and <= longestTrialFloor (575 ms).
TRIAL_FLOOR_MS = 360
TRIAL_CEILING_MS = 575
MUST_TRIAL_RATIO = 2.0
# Whole-run allowances, used only when no trial rolled back. Justified in the docstring.
STALE_ALLOWANCE = 0
RECOVERY_ALLOWANCE = 15
BELOW_ALLOWANCE = 0


@dataclass(frozen=True)
class Row:
    name: str
    mbps: float
    rtt_ms: int
    seconds: int
    rung: str
    ratio: float | None


def rate_text(mbps):
    return f"{mbps:.4f}".rstrip("0").rstrip(".")


def default_rows():
    rows = []
    for rung, mbps in (("compact", 0.25), ("rung125", 1.25)):
        for ratio in (1.1, 1.3, 1.55, 2.0, 4.0):
            rows.append(Row(f"{rung}-{rate_text(ratio)}x", mbps * ratio, 560, 75, rung, ratio))
    rows.append(Row("link-2m-800", 2.0, 800, 90, "link", None))
    return rows


def clock_secs(stamp):
    hours, minutes, rest = stamp.split(":")
    return int(hours) * 3600 + int(minutes) * 60 + float(rest)


def load_logs(folder, stem):
    folder = Path(folder)
    host = (folder / f"{stem}.host.log").read_text()
    device = (folder / f"{stem}.device.txt").read_text()
    started = clock_secs(re.search(CLOCK + r" \S+: connected 1 at", device).group(1))

    def at(stamp):
        return clock_secs(stamp) - started

    targets = [(round(at(stamp), 3), int(rate), int(fps)) for stamp, rate, fps in
               re.findall(CLOCK + r" Targets: (\d+) bit/s (\d+) fps", host)]
    frames = [(at(stamp), float(age)) for stamp, age in
              re.findall(CLOCK + r" \S+: frame \d+ at [\d.]+ key [01] age ([\d.]+)", device)]
    waits = [(at(stamp), int(count)) for stamp, count in
             re.findall(CLOCK + r" \[1s\].*?net\.waitKey (\d+)", host)]
    drops = [(at(stamp), int(count)) for stamp, count in
             re.findall(CLOCK + r" \[1s\].*?net\.dropped (\d+)", host)]
    stale = [at(stamp) for stamp in re.findall(CLOCK + r" .*discarded stale frame", device)]
    return targets, frames, waits, drops, stale


def trials(targets):
    """(start, stable, pulse, end, outcome) for each upward move at a constant fps."""
    found = []
    index = 1
    while index < len(targets):
        when, rate, fps = targets[index]
        _, previous, previous_fps = targets[index - 1]
        if rate > previous and fps == previous_fps and rate not in RUNGS:
            back = next((j for j in range(index + 1, len(targets)) if targets[j][1] != rate), None)
            if back is None:
                found.append((when, previous, rate, None, "open"))
                break
            ended, restored, _ = targets[back]
            if restored > previous:
                found.append((when, previous, rate, ended, "commit"))
                index = back + 1
                continue
            promoted = next((item for item in targets[back + 1:]
                             if item[0] <= ended + 3 and item[1] > previous and item[1] in RUNGS), None)
            if promoted and all(item[1] >= previous for item in targets[back + 1:] if item[0] < promoted[0]):
                found.append((when, previous, rate, ended, "commit"))
                index = targets.index(promoted) + 1
                continue
            found.append((when, previous, rate, ended, "rollback"))
            index = back + 1
            continue
        if rate > previous and fps == previous_fps and index + 1 < len(targets):
            nxt, nxt_rate, _ = targets[index + 1]
            found.append((when, previous, rate, nxt, "commit" if nxt_rate > previous else "rollback"))
            index += 2
            continue
        if rate > previous and fps == previous_fps:
            found.append((when, previous, rate, None, "open"))
        index += 1
    return found


def in_trial(when, failed):
    return any(start - TRIAL_PAD[0] <= when <= (end if end is not None else start) + TRIAL_PAD[1]
               for start, _, _, end, _ in failed)


def downsteps_below_promoted(targets):
    """Rung samples below the highest rung seen so far.

    The opening rung and a pulse are not downsteps. A later rung below one a
    commit has reached is: that is a promotion the session did not keep.
    """
    peak = None
    found = []
    for when, rate, _fps in targets:
        if rate not in RUNGS:
            continue
        if peak is None or rate > peak:
            peak = rate
            continue
        if rate < peak:
            found.append((when, rate))
    return found


def metrics_of(targets, frames, waits, drops, stale):
    ages = [age for _, age in frames]
    found = trials(targets)
    failed = [item for item in found if item[4] == "rollback"]
    peak = max([age for when, age in frames if in_trial(when, failed)] or [0])
    below = []
    for start, stable, _, end, _ in failed:
        nxt = next((item[0] for item in found if item[0] > end), 1e9)
        below += [(when, rate) for when, rate, _ in targets if end < when < nxt and rate < stable]
    return {
        "p50": statistics.median(ages) if ages else 0,
        "peak_fail": peak,
        "failed": len(failed),
        "trials": found,
        "stale_drops": sum(count for when, count in drops if in_trial(when, failed))
        + sum(1 for when in stale if in_trial(when, failed)),
        "recovery_keys": sum(count for when, count in waits if in_trial(when, failed)),
        "below": below,
        "stale_run": sum(count for _, count in drops) + len(stale),
        "recovery_run": sum(count for _, count in waits),
        "below_run": downsteps_below_promoted(targets),
        "frames": len(ages),
    }


def side_metrics(folder, stem):
    return metrics_of(*load_logs(folder, stem))


def trial_counts(candidate):
    """Committed, rolled back, and inconclusive trials. An unfinished pulse is inconclusive."""
    committed = rolled = inconclusive = 0
    for item in candidate["trials"]:
        outcome = item[4]
        if outcome == "commit":
            committed += 1
        elif outcome == "rollback":
            rolled += 1
        else:
            inconclusive += 1
    return committed, rolled, inconclusive


def in_trial_band(row):
    return TRIAL_FLOOR_MS <= row.rtt_ms <= TRIAL_CEILING_MS


def expects_trial(row):
    return in_trial_band(row) and row.ratio is not None and row.ratio >= MUST_TRIAL_RATIO


def judge(candidate, base, row):
    """Names of the gates this candidate missed against base. Empty means it passed.

    A rolled-back trial keeps the window counts, judged against zero, and the
    peak age. Otherwise stale drops, recovery keyframes and downsteps are the
    whole run, judged against base plus the allowance. The median always counts.
    """
    misses = []
    if expects_trial(row) and not candidate["trials"]:
        misses.append("no-trial-at-2x")
    if not in_trial_band(row) and candidate["trials"]:
        misses.append("trial-outside-band")
    if candidate["failed"]:
        limit = base["p50"] + PEAK_SLACK_MS
        if candidate["peak_fail"] > limit:
            misses.append(f"peak-fail {candidate['peak_fail']:.0f}>{limit:.0f}")
        if candidate["stale_drops"] != 0:
            misses.append(f"stale {candidate['stale_drops']}")
        if candidate["recovery_keys"] != 0:
            misses.append(f"recovery {candidate['recovery_keys']}")
        if candidate["below"]:
            misses.append(f"below {candidate['below']}")
    else:
        stale_limit = base["stale_run"] + STALE_ALLOWANCE
        if candidate["stale_run"] > stale_limit:
            misses.append(f"stale {candidate['stale_run']}>{stale_limit}")
        recovery_limit = base["recovery_run"] + RECOVERY_ALLOWANCE
        if candidate["recovery_run"] > recovery_limit:
            misses.append(f"recovery {candidate['recovery_run']}>{recovery_limit}")
        below_limit = len(base["below_run"]) + BELOW_ALLOWANCE
        if len(candidate["below_run"]) > below_limit:
            misses.append(f"below {len(candidate['below_run'])}>{below_limit} {candidate['below_run']}")
    if candidate["p50"] > base["p50"] + MEDIAN_SLACK_MS:
        misses.append(f"median {candidate['p50']:.1f}>{base['p50'] + MEDIAN_SLACK_MS:.1f}")
    return misses


def verdict_text(row, candidate, misses):
    if misses:
        return "MISS " + ", ".join(misses)
    if not in_trial_band(row):
        return "pass excluded band"
    if not candidate["trials"]:
        return "pass no-trial"
    return "pass"


def format_row(row, base, candidate, misses):
    limit = base["p50"] + PEAK_SLACK_MS
    if candidate["failed"]:
        stale_cell = str(candidate["stale_drops"])
        recovery_cell = str(candidate["recovery_keys"])
        below_cell = "none" if not candidate["below"] else str(candidate["below"])
    else:
        stale_cell = f"{candidate['stale_run']}/{base['stale_run']}"
        recovery_cell = f"{candidate['recovery_run']}/{base['recovery_run']}"
        if not candidate["below_run"] and not base["below_run"]:
            below_cell = "none"
        else:
            below_cell = f"{len(candidate['below_run'])}/{len(base['below_run'])}"
    peak = "no-trial" if not candidate["trials"] else f"{candidate['peak_fail']:8.1f}"
    committed, rolled, inconclusive = trial_counts(candidate)
    return (f"{row.name:<16} {rate_text(row.mbps):>8} {row.rtt_ms:>5}  "
            f"{base['p50']:7.1f} {candidate['p50']:7.1f} {peak:>8} {limit:7.1f}  "
            f"{stale_cell:>7} {recovery_cell:>9}  {below_cell:<12} "
            f"{committed}/{rolled}/{inconclusive:<3} {verdict_text(row, candidate, misses)}")


def table_header():
    return (f"{'row':<16} {'Mbit/s':>8} {'RTT':>5}  {'baseP50':>7} {'newP50':>7} {'peakFail':>8} {'limit':>7}  "
            f"{'stale':>7} {'recovery':>9}  {'below':<12} {'c/r/i':<7} verdict")


def install_harness(source, pacing_out, side):
    source = Path(source)
    binary = source / ".build" / "release" / "Harness" if source.is_dir() else source
    if not binary.is_file():
        raise SystemExit(f"upstep-sweep: no harness at {source}")
    dest = Path(pacing_out) / side / ".build" / "release" / "Harness"
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_symlink() or dest.exists():
        dest.unlink()
    dest.symlink_to(binary.resolve())


def ensure_pair(base, candidate, pacing_out, skip_build):
    pacing_out = Path(pacing_out)
    pacing_out.mkdir(parents=True, exist_ok=True)
    base_path = Path(base)
    if base_path.exists():
        install_harness(base_path, pacing_out, "base")
    else:
        stamp = pacing_out / "base.ref"
        ready = (pacing_out / "base" / ".build" / "release" / "Harness").is_file() and stamp.is_file()
        if not (skip_build and ready and stamp.read_text().strip() == base):
            env = {**os.environ, "PACING_OUT": str(pacing_out)}
            subprocess.run(["nice", "-n", "10", str(HERE / "build.sh"), base], cwd=SILL, env=env, check=True)
            stamp.write_text(base + "\n")
    if candidate:
        install_harness(candidate, pacing_out, "new")
    elif not (pacing_out / "new" / ".build" / "release" / "Harness").is_file():
        raise SystemExit("upstep-sweep: no candidate harness; build the working tree or pass --candidate")


def load_mobile_net():
    spec = importlib.util.spec_from_file_location("pacing_mobile_net", HERE / "mobile-net.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def run_rows(rows, seed, output, seconds, pacing_out):
    module = load_mobile_net()
    output.mkdir(parents=True, exist_ok=True)
    env = {**os.environ, "PACING_OUT": str(pacing_out)}
    misses = []
    print(table_header())
    for row in rows:
        span = seconds or row.seconds
        case = module.Case(row.name, span, f"--rate-mbps {rate_text(row.mbps)} --delay-ms {row.rtt_ms}",
                           "--follow-targets")
        previous = os.environ.get("PACING_OUT")
        os.environ["PACING_OUT"] = env["PACING_OUT"]
        os.environ["PACING_QUIET"] = "1"
        try:
            with ThreadPoolExecutor(max_workers=2) as pool:
                jobs = [pool.submit(module.replay, case, seed, side, output) for side in ("base", "new")]
                for job in jobs:
                    job.result()
        finally:
            os.environ.pop("PACING_QUIET", None)
            if previous is None:
                os.environ.pop("PACING_OUT", None)
            else:
                os.environ["PACING_OUT"] = previous
        base = side_metrics(output, f"{row.name}-{seed}-base")
        candidate = side_metrics(output, f"{row.name}-{seed}-new")
        row_misses = judge(candidate, base, row)
        print(format_row(row, base, candidate, row_misses), flush=True)
        if row_misses:
            misses.append(row.name)
    print(f"{len(rows) - len(misses)} passed, {len(misses)} missed")
    return misses


def self_test():
    base = side_metrics(FIXTURE, "high-rtt-2m-1-base")
    new = side_metrics(FIXTURE, "high-rtt-2m-1-new")
    # Trimmed from the round-2 2 Mbit/s, 560 ms pair. Base never leaves Compact.
    # The candidate commits off Compact and 0.65 Mbit/s, then rolls the 1.25 pulse back.
    # 2 Mbit/s is 8× Compact, inside the band, so this row is required to trial. It does.
    fixture_row = Row("fixture-2m-560", 2.0, 560, 36, "link", 8.0)
    below_2x = next(row for row in default_rows() if row.name == "compact-1.1x")
    at_2x = next(row for row in default_rows() if row.name == "compact-2x")
    excluded = next(row for row in default_rows() if row.name == "link-2m-800")
    assert base["trials"] == [], base["trials"]
    assert base["failed"] == 0 and base["frames"] > 100 and base["p50"] > 0
    outcomes = [item[4] for item in new["trials"]]
    assert outcomes == ["commit", "commit", "rollback"], outcomes
    assert [(item[1], item[2]) for item in new["trials"]] == [
        (250_000, 812_500), (650_000, 1_562_500), (1_250_000, 3_125_000)]
    assert new["failed"] == 1 and new["frames"] == 841 and base["frames"] == 520
    # Nine recovery keyframes follow the first commit and sit outside the rollback
    # window. The failed trial still judges that window, which is empty.
    assert new["stale_drops"] == 0 and new["recovery_keys"] == 0 and new["below"] == []
    assert new["recovery_run"] == 9 and new["stale_run"] == 0 and new["below_run"] == []
    assert base["recovery_run"] == 0 and base["stale_run"] == 0 and base["below_run"] == []
    assert abs(base["p50"] - 286.64) < 0.001, base["p50"]
    assert abs(new["p50"] - 300.435) < 0.001, new["p50"]
    assert abs(new["peak_fail"] - 558.538) < 0.001, new["peak_fail"]
    assert judge(new, base, fixture_row) == []
    louder = dict(new, peak_fail=base["p50"] + PEAK_SLACK_MS + 1)
    assert any(item.startswith("peak-fail") for item in judge(louder, base, fixture_row))
    assert any(item.startswith("stale") for item in judge(dict(new, stale_drops=2), base, fixture_row))
    assert any(item.startswith("recovery") for item in judge(dict(new, recovery_keys=1), base, fixture_row))
    assert any(item.startswith("below") for item in judge(dict(new, below=[(1.0, 250000)]), base, fixture_row))
    assert any(item.startswith("median") for item in judge(
        dict(new, p50=base["p50"] + MEDIAN_SLACK_MS + 1), base, fixture_row))
    assert trial_counts(new) == (2, 1, 0)
    # The base trace scored as the candidate never starts a trial. Below 2× that passes.
    no_trial = side_metrics(FIXTURE, "high-rtt-2m-1-base")
    assert no_trial["trials"] == [] and trial_counts(no_trial) == (0, 0, 0)
    assert judge(no_trial, base, below_2x) == []
    assert "pass no-trial" in format_row(below_2x, base, no_trial, [])
    # Those window fields are zero. Filling them must not fail a row with no rollback.
    stuffed = dict(no_trial, stale_drops=4, recovery_keys=4, below=[(1.0, 250_000)])
    assert judge(stuffed, base, below_2x) == []
    assert judge(dict(no_trial, recovery_run=RECOVERY_ALLOWANCE), base, below_2x) == []
    assert any(item.startswith("recovery") for item in judge(
        dict(no_trial, recovery_run=RECOVERY_ALLOWANCE + 1), base, below_2x))
    assert any(item.startswith("stale") for item in judge(dict(no_trial, stale_run=1), base, below_2x))
    assert any(item.startswith("below") for item in judge(
        dict(no_trial, below_run=[(1.0, 250_000)]), base, below_2x))
    assert any(item.startswith("median") for item in judge(
        dict(no_trial, p50=base["p50"] + MEDIAN_SLACK_MS + 1), base, below_2x))
    assert judge(no_trial, base, at_2x) == ["no-trial-at-2x"]
    assert judge(new, base, excluded) == ["trial-outside-band"]
    assert judge(no_trial, base, excluded) == []
    assert "pass excluded band" in format_row(excluded, base, no_trial, [])
    assert in_trial_band(Row("floor", 1.0, TRIAL_FLOOR_MS, 1, "compact", 2.0))
    assert in_trial_band(Row("ceiling", 1.0, TRIAL_CEILING_MS, 1, "compact", 2.0))
    assert not in_trial_band(Row("under", 1.0, TRIAL_FLOOR_MS - 1, 1, "compact", 2.0))
    assert not in_trial_band(Row("over", 1.0, TRIAL_CEILING_MS + 1, 1, "compact", 2.0))
    # The fixture's new trace with the rollback cut away, then a stale drop and a
    # downstep after the committed promotion. The whole-run gates have to miss.
    targets, frames, waits, drops, stale = load_logs(FIXTURE, "high-rtt-2m-1-new")
    found = trials(targets)
    promoted = next(item for item in targets
                    if item[0] > found[1][3] and item[1] in RUNGS and item[1] > found[1][1])
    cut = [item for item in targets if item[0] <= promoted[0]]
    quiet = metrics_of(cut, frames, waits, drops, stale)
    assert [item[4] for item in quiet["trials"]] == ["commit", "commit"], quiet["trials"]
    assert quiet["failed"] == 0 and judge(quiet, base, fixture_row) == [], judge(quiet, base, fixture_row)
    mutated = metrics_of(
        cut + [(round(promoted[0] + 4, 3), 250_000, 15)],
        frames, waits, drops + [(round(promoted[0] + 4.5, 3), 1)], stale)
    mutation = judge(mutated, base, fixture_row)
    assert [item.split()[0] for item in mutation] == ["stale", "below"], mutation
    print("self-test passed")
    print(f"fixture base p50 {base['p50']:.3f} frames {base['frames']}; "
          f"new p50 {new['p50']:.3f} peakFail {new['peak_fail']:.3f} "
          f"frames {new['frames']} trials {outcomes}")
    print("no-trial row (base trace scored as new, below 2×) passed")
    print("excluded band (no trial at 800 ms) passed")
    print("mutation after a committed promotion missed: " + ", ".join(mutation))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--base", default="0646a7e1", help="git revision, Harness binary, or side directory")
    parser.add_argument("--candidate", default="", help="Harness binary or side directory; default is the built working tree")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--rows", default="", help="comma-separated row names; default is the full matrix")
    parser.add_argument("--seconds", type=int, default=0, help="override every row's duration")
    parser.add_argument("--pacing-out", type=Path, default=SILL / ".build" / "pacing")
    parser.add_argument("--skip-build", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    if args.out is None:
        parser.error("--out is required unless --self-test")
    wanted = set(args.rows.split(",")) if args.rows else None
    rows = [row for row in default_rows() if wanted is None or row.name in wanted]
    if wanted and len(rows) != len(wanted):
        known = ", ".join(row.name for row in default_rows())
        parser.error(f"unknown row in {args.rows}; known rows: {known}")
    ensure_pair(args.base, args.candidate, args.pacing_out, args.skip_build)
    missed = run_rows(rows, args.seed, args.out, args.seconds, args.pacing_out)
    if missed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
