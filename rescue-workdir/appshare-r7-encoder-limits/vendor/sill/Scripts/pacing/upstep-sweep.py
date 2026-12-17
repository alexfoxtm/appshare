#!/usr/bin/env python3
"""Opt-in long-RTT up-step qualification. Too slow for Tests/checks/run-all.sh.

The live rows drive the pacing loopback harness (host, bottleneck, device) at a
chosen rate and RTT, the same path as Scripts/pacing/mobile-net.py. Each row is
paired with a base build. Harness compiles go through nice. The timed runs do not.

Usage, from vendor/sill:

  python3 Scripts/pacing/upstep-sweep.py --self-test
  python3 Scripts/pacing/upstep-sweep.py --score DIR [--score DIR]
  python3 Scripts/pacing/upstep-sweep.py --out DIR [--base REV|PATH] [--seed N]
      [--rows NAME,NAME] [--seconds N] [--pacing-out DIR] [--skip-build]

--base defaults to 0646a7e1. Pass a git revision to build that side, or a path
to a Harness binary or a side directory that already contains
.build/release/Harness. The candidate is the working tree, built as "new",
unless --candidate is a Harness path or a side directory.

--score reads saved {row}-{seed}-{side}.host.log pairs and does not build or
run the harness. Repeat it to pool seeds. A tripwire that fires on three or
more paired seeds of one row is a miss; fewer seeds stay a held verdict.
Copies of the same seed count once.

Rows use 560 ms RTT unless the name says otherwise. The link is the ratio times
the stable rung. Compact is 0.25 Mbit/s (compact-1.1x, compact-1.3x,
compact-1.55x, compact-2x, compact-4x). compact-2x-kf8 is that 2× Compact row
with an 8 KB keyframe, so the harness can actually start a trial. The 1.25
Mbit/s rung is the same ratios under rung125-. link-2m-800 is 2 Mbit/s at 800 ms.

A row fails when any of these is false.

  A trial is allowed only while the row's RTT (the shaped delay) is 360–575 ms,
  the band in AwayVideoQuality (rtt floor at least 360 ms, and at most
  longestTrialFloor, 575 ms). A trial outside that band is "trial-outside-band".
  link-2m-800 is 800 ms. With no trial it passes as "excluded band".

  Inside the band, a link at least 2× its stable rung has to start a trial only
  when the base trace has 8 consecutive clean 1 s samples. A clean sample has
  no net.waitKey and no net.dropped. A gap wider than 1.6 s breaks the run.
  Without those 8 seconds the row prints "skip harness-limit" and is left out
  of the passed count. compact-2x-kf8 exists so a Compact row can meet the bar;
  no trial there, on a base that is clean for 8 seconds, is "no-trial-at-2x".

  net.waitKey counts frames withheld while a keyframe is awaited, not keyframes.
  An episode is a run of consecutive 1 s host lines with waitKey above zero.
  On a base with no episode, each new episode has to start within 1 s before a
  committed trial through 3 s after that trial's pulse ends. Any other episode
  misses. A withheld-frame total is not compared on a clean base: two commits
  cost two episodes, and one episode at 24–30 fps is already more than 15 frames.

  Where no trial starts and the base itself has episodes, new and base run the
  same path. The withheld-frame total outside any failed trial may exceed base
  by max(15, 25% of base). One or two seeds that cross it print
  "tripwire, needs 3 seeds", which is neither a pass nor a miss. Three or more
  paired seeds that each cross it miss.

  A rolled-back trial: peak frame age in that trial <= base median + 370 ms.
  Inside its window only (1 s before the pulse through 3 s after it ends):
  0 stale drops, 0 withheld frames, and no downstep below that trial's stable
  rung. Those window counts are not a substitute for the rest of the run.
  Outside every failed-trial window, on every row:
  new stale drops <= base stale drops. The saved pairs are 0/0, so the
  allowance is 0.
  new downsteps <= base downsteps. A downstep is a rung target below the
  highest rung seen so far. The allowance is 0.
  median frame age <= base + max(15, 30 ÷ link Mbit/s) ms. The 15 ms floor
  holds at 2 Mbit/s and above. At 1.625 Mbit/s the allowance is 18.5 ms.

The trials column is committed/rolled-back/inconclusive. An unfinished pulse
counts as inconclusive. So does a raised pulse: it returns to the same stable
and another upward pulse starts within 3 s. That re-arm is not a failed trial.
A congested retry waits out a doubled upwardWait, about 16 s, and stays a
rollback. The Targets log has no outcome word; the gap is the evidence.

Stale drops are host net.dropped counts plus device "discarded stale frame"
lines. Withheld frames are host net.waitKey counts.

The script prints one table and exits non-zero only when a row misses. A skip
or a one-seed tripwire is held. The stale, episodes and below columns are
new/base outside any failed-trial window. Window failures are named in the
verdict.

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

HERE = Path(__file__).resolve().parent
SILL = HERE.parent.parent
FIXTURE = HERE / "fixtures" / "upstep-2m-560"
RUNGS = {250_000, 650_000, 1_250_000, 2_500_000, 5_000_000, 9_000_000, 15_000_000}
CLOCK = r"(\d\d:\d\d:\d\d\.\d+)"
PEAK_SLACK_MS = 370
# Median allowance is base + max(15, 30 ÷ link Mbit/s) ms. 30 is 15 × 2.
# At 2 Mbit/s that is 15, and faster links stay on the 15 ms floor.
MEDIAN_SLACK_MS = 15
MEDIAN_LINK_MS = 30
TRIAL_PAD = (1, 3)
# Item A's trial band: rtt floor >= 360 ms and <= longestTrialFloor (575 ms).
TRIAL_FLOOR_MS = 360
TRIAL_CEILING_MS = 575
MUST_TRIAL_RATIO = 2.0
# Whole-run allowances outside failed-trial windows.
STALE_ALLOWANCE = 0
BELOW_ALLOWANCE = 0
# A commit owns an episode from 1 s before the pulse through 3 s after it ends.
EPISODE_LEAD_S = 1.0
EPISODE_SLACK_S = 3.0
# Host [1s] lines are one second apart. A wider gap splits an episode and a clean run.
TICK_GAP_S = 1.6
# Eight consecutive clean 1 s samples. Shorter than that, a 2× row cannot show a trial.
CLEAN_RUN_S = 8
# Raised re-arms at once. A congested retry waits out a doubled upwardWait (about 16 s).
RAISED_FOLLOW_S = 3.0
TRIPWIRE_FLOOR = 15
TRIPWIRE_FRACTION = 0.25
TRIPWIRE_SEEDS = 3
KF8_BYTES = 8000


@dataclass(frozen=True)
class Row:
    name: str
    mbps: float
    rtt_ms: int
    seconds: int
    rung: str
    ratio: float | None
    kf: int | None = None


def rate_text(mbps):
    return f"{mbps:.4f}".rstrip("0").rstrip(".")


def default_rows():
    rows = []
    for rung, mbps in (("compact", 0.25), ("rung125", 1.25)):
        for ratio in (1.1, 1.3, 1.55, 2.0, 4.0):
            rows.append(Row(f"{rung}-{rate_text(ratio)}x", mbps * ratio, 560, 75, rung, ratio))
        if rung == "compact":
            rows.append(Row("compact-2x-kf8", mbps * 2.0, 560, 75, rung, 2.0, kf=KF8_BYTES))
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
    ticks = []
    for stamp, rest in re.findall(CLOCK + r" \[1s\](.*)", host):
        wait = re.search(r"net\.waitKey (\d+)", rest)
        dropped = re.search(r"net\.dropped (\d+)", rest)
        ticks.append((round(at(stamp), 3), int(wait.group(1)) if wait else 0,
                      int(dropped.group(1)) if dropped else 0))
    waits = [(when, count) for when, count, _dropped in ticks if count]
    drops = [(when, count) for when, _wait, count in ticks if count]
    stale = [at(stamp) for stamp in re.findall(CLOCK + r" .*discarded stale frame", device)]
    return targets, frames, waits, drops, stale, ticks


def trials(targets):
    """(start, stable, pulse, end, outcome) for each upward move at a constant fps.

    A pulse that returns to the same stable is a commit when a higher rung
    follows within 3 s and the rate never dips. It is raised when another
    upward pulse starts within RAISED_FOLLOW_S: the session stayed on the
    stable rung and re-armed at once. It is a rollback otherwise. A raised
    pulse is not a failed trial.
    """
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
                             if item[0] <= ended + EPISODE_SLACK_S and item[1] > previous and item[1] in RUNGS), None)
            if promoted and all(item[1] >= previous for item in targets[back + 1:] if item[0] < promoted[0]):
                found.append((when, previous, rate, ended, "commit"))
                index = targets.index(promoted) + 1
                continue
            if restored == previous and raised_follow(targets, back, ended, previous):
                found.append((when, previous, rate, ended, "raised"))
                index = back + 1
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


def raised_follow(targets, back, ended, previous):
    """True when another upward non-rung pulse starts within RAISED_FOLLOW_S of ended."""
    for j in range(back + 1, len(targets)):
        when, rate, fps = targets[j]
        if when > ended + RAISED_FOLLOW_S:
            return False
        prev_rate, prev_fps = targets[j - 1][1], targets[j - 1][2]
        if rate > prev_rate and fps == prev_fps and rate not in RUNGS and prev_rate == previous:
            return True
    return False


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


def split_runs(ticks):
    """Groups of [1s] ticks. A gap wider than TICK_GAP_S starts a new group."""
    group = []
    previous = None
    for tick in ticks:
        when = tick[0]
        if previous is not None and when - previous > TICK_GAP_S and group:
            yield group
            group = []
        group.append(tick)
        previous = when
    if group:
        yield group


def episodes_of(ticks):
    """(start, end, frames) for each run of consecutive 1 s lines with waitKey > 0."""
    found = []
    for group in split_runs(ticks):
        start = end = None
        frames = 0
        for when, wait, _dropped in group:
            if wait > 0:
                if start is None:
                    start = when
                end = when
                frames += wait
            elif start is not None:
                found.append((round(start, 3), round(end, 3), frames))
                start = end = None
                frames = 0
        if start is not None:
            found.append((round(start, 3), round(end, 3), frames))
    return found


def longest_clean(ticks):
    """Longest run of consecutive clean 1 s samples. A gap wider than TICK_GAP_S breaks it."""
    best = 0
    for group in split_runs(ticks):
        run = 0
        for _when, wait, dropped in group:
            if wait == 0 and dropped == 0:
                run += 1
                if run > best:
                    best = run
            else:
                run = 0
    return best


def episode_owned(start, commits):
    for began, _stable, _pulse, ended, _outcome in commits:
        if ended is None:
            continue
        if began - EPISODE_LEAD_S <= start <= ended + EPISODE_SLACK_S:
            return True
    return False


def metrics_of(targets, frames, waits, drops, stale, ticks):
    ages = [age for _, age in frames]
    found = trials(targets)
    failed = [item for item in found if item[4] == "rollback"]
    peak = max([age for when, age in frames if in_trial(when, failed)] or [0])
    below = []
    for _start, stable, _pulse, end, _outcome in failed:
        below += [(when, rate) for when, rate, _fps in targets
                  if end < when <= end + TRIAL_PAD[1] and rate < stable]
    withheld_window = sum(count for when, count in waits if in_trial(when, failed))
    stale_window = (sum(count for when, count in drops if in_trial(when, failed))
                    + sum(1 for when in stale if in_trial(when, failed)))
    stale_out = (sum(count for when, count in drops if not in_trial(when, failed))
                 + sum(1 for when in stale if not in_trial(when, failed)))
    withheld_out = sum(count for when, count in waits if not in_trial(when, failed))
    below_run = downsteps_below_promoted(targets)
    below_out = [(when, rate) for when, rate in below_run if not in_trial(when, failed)]
    return {
        "p50": statistics.median(ages) if ages else 0,
        "peak_fail": peak,
        "failed": len(failed),
        "trials": found,
        "stale_drops": stale_window,
        "withheld": withheld_window,
        "below": below,
        "stale_run": sum(count for _, count in drops) + len(stale),
        "stale_out": stale_out,
        "withheld_run": sum(count for _, count in waits),
        "withheld_out": withheld_out,
        "below_run": below_run,
        "below_out": below_out,
        "episodes": episodes_of(ticks),
        "clean_s": longest_clean(ticks),
        "frames": len(ages),
    }


def side_metrics(folder, stem):
    return metrics_of(*load_logs(folder, stem))


def trial_counts(candidate):
    """Committed, rolled back, and inconclusive trials.

    An unfinished pulse is inconclusive. A raised re-arm is inconclusive too:
    it did not fail, and it did not promote.
    """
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


def median_slack(row):
    """Milliseconds added to the base median for this row's link rate."""
    return max(MEDIAN_SLACK_MS, MEDIAN_LINK_MS / row.mbps)


def expects_trial(row, base):
    return (in_trial_band(row) and row.ratio is not None and row.ratio >= MUST_TRIAL_RATIO
            and base["clean_s"] >= CLEAN_RUN_S)


def tripwire_limit(base_frames):
    return base_frames + max(TRIPWIRE_FLOOR, TRIPWIRE_FRACTION * base_frames)


def tripwire_hit(candidate, base, row):
    """Withheld frames above the tripwire, only where no trial is required.

    A clean base is judged by episodes, not by this total. A base that already
    has 8 clean seconds is judged by no-trial-at-2x when the ratio requires a trial.
    """
    if candidate["trials"] or not base["episodes"] or expects_trial(row, base):
        return False
    return candidate["withheld_out"] > tripwire_limit(base["withheld_out"])


def harness_skip(candidate, base, row):
    return (not candidate["trials"] and in_trial_band(row) and row.ratio is not None
            and row.ratio >= MUST_TRIAL_RATIO and base["clean_s"] < CLEAN_RUN_S)


def cross_seed_miss(trip_count):
    return trip_count >= TRIPWIRE_SEEDS


def judge(candidate, base, row):
    """Names of the gates this candidate missed against base. Empty means no hard miss.

    Window counts apply when a trial rolled back, against zero. Stale drops,
    unattributed withheld-frame episodes and downsteps are always judged
    outside those windows. A tripwire or a harness skip is not a miss; see
    verdict_text.
    """
    misses = []
    if expects_trial(row, base) and not candidate["trials"]:
        misses.append("no-trial-at-2x")
    if not in_trial_band(row) and candidate["trials"]:
        misses.append("trial-outside-band")
    failed = [item for item in candidate["trials"] if item[4] == "rollback"]
    if candidate["failed"]:
        limit = base["p50"] + PEAK_SLACK_MS
        if candidate["peak_fail"] > limit:
            misses.append(f"peak-fail {candidate['peak_fail']:.0f}>{limit:.0f}")
        if candidate["stale_drops"] != 0:
            misses.append(f"stale {candidate['stale_drops']}")
        if candidate["withheld"] != 0:
            misses.append(f"withheld {candidate['withheld']}")
        if candidate["below"]:
            misses.append(f"below {candidate['below']}")
    stale_limit = base["stale_out"] + STALE_ALLOWANCE
    if candidate["stale_out"] > stale_limit:
        misses.append(f"stale {candidate['stale_out']}>{stale_limit}")
    below_limit = len(base["below_out"]) + BELOW_ALLOWANCE
    if len(candidate["below_out"]) > below_limit:
        misses.append(f"below {len(candidate['below_out'])}>{below_limit} {candidate['below_out']}")
    if not base["episodes"]:
        commits = [item for item in candidate["trials"] if item[4] == "commit"]
        for start, _end, _frames in candidate["episodes"]:
            if in_trial(start, failed):
                continue
            if not episode_owned(start, commits):
                misses.append(f"episode {start}")
    median_limit = base["p50"] + median_slack(row)
    if candidate["p50"] > median_limit:
        misses.append(f"median {candidate['p50']:.1f}>{median_limit:.1f}")
    return misses


def verdict_text(row, candidate, base, misses):
    if misses:
        return "MISS " + ", ".join(misses)
    if tripwire_hit(candidate, base, row):
        return "tripwire, needs 3 seeds"
    if harness_skip(candidate, base, row):
        return "skip harness-limit"
    if not in_trial_band(row):
        return "pass excluded band"
    if not candidate["trials"]:
        return "pass no-trial"
    return "pass"


def tally(verdicts):
    passed = sum(item.startswith("pass") for item in verdicts)
    missed = sum(item.startswith("MISS") for item in verdicts)
    return passed, missed, len(verdicts) - passed - missed


def format_row(row, base, candidate, misses):
    limit = base["p50"] + PEAK_SLACK_MS
    stale_cell = f"{candidate['stale_out']}/{base['stale_out']}"
    episode_cell = f"{len(candidate['episodes'])}/{len(base['episodes'])}"
    if not candidate["below_out"] and not base["below_out"]:
        below_cell = "none"
    else:
        below_cell = f"{len(candidate['below_out'])}/{len(base['below_out'])}"
    peak = "no-trial" if not candidate["trials"] else f"{candidate['peak_fail']:8.1f}"
    committed, rolled, inconclusive = trial_counts(candidate)
    return (f"{row.name:<16} {rate_text(row.mbps):>8} {row.rtt_ms:>5}  "
            f"{base['p50']:7.1f} {candidate['p50']:7.1f} {peak:>8} {limit:7.1f}  "
            f"{stale_cell:>7} {episode_cell:>9}  {below_cell:<12} "
            f"{committed}/{rolled}/{inconclusive:<3} {verdict_text(row, candidate, base, misses)}")


def table_header():
    return (f"{'row':<16} {'Mbit/s':>8} {'RTT':>5}  {'baseP50':>7} {'newP50':>7} {'peakFail':>8} {'limit':>7}  "
            f"{'stale':>7} {'episodes':>9}  {'below':<12} {'c/r/i':<7} verdict")


def install_harness(source, pacing_out, side):
    source = Path(source)
    binary = source / ".build" / "release" / "Harness" if source.is_dir() else source
    if not binary.is_file():
        raise SystemExit(f"upstep-sweep: no harness at {source}")
    # Resolve the input before touching the destination. The selected output can
    # already be that binary; unlinking it first would leave a symlink to itself.
    target = binary.resolve()
    dest = Path(pacing_out) / side / ".build" / "release" / "Harness"
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() or dest.is_symlink():
        if dest.resolve() == target:
            return
        dest.unlink()
    dest.symlink_to(target)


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
    verdicts = []
    print(table_header())
    for row in rows:
        span = seconds or row.seconds
        host = "--follow-targets" if row.kf is None else f"--follow-targets --kf {row.kf}"
        case = module.Case(row.name, span, f"--rate-mbps {rate_text(row.mbps)} --delay-ms {row.rtt_ms}", host)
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
        text = verdict_text(row, candidate, base, row_misses)
        print(format_row(row, base, candidate, row_misses), flush=True)
        verdicts.append(text)
    passed, missed, held = tally(verdicts)
    print(f"{passed} passed, {missed} missed, {held} held")
    return [row.name for row, text in zip(rows, verdicts) if text.startswith("MISS")]


def parse_stem(stem):
    """(row, seed, side) from {row}-{seed}-{base|new}, longest row name first."""
    for row in sorted(default_rows(), key=lambda item: len(item.name), reverse=True):
        prefix = row.name + "-"
        if not stem.startswith(prefix):
            continue
        match = re.fullmatch(r"(\d+)-(base|new)", stem[len(prefix):])
        if match:
            return row, int(match.group(1)), match.group(2)
    return None


def score_dirs(dirs):
    """Score saved pairs. Returns row-level miss labels, including a 3-seed tripwire."""
    missed = []
    trips = {}
    seen = {}
    verdicts = []
    for folder in dirs:
        folder = Path(folder)
        pairs = {}
        for host in sorted(folder.rglob("*.host.log")):
            parsed = parse_stem(host.name.removesuffix(".host.log"))
            if parsed is None:
                continue
            row, seed, side = parsed
            slot = pairs.setdefault((str(host.parent), row.name, seed),
                                    {"row": row, "folder": host.parent, "seed": seed})
            slot[side] = True
        if not pairs:
            continue
        print(f"# {folder}")
        print(table_header())
        for key in sorted(pairs, key=lambda item: (item[1], item[2])):
            slot = pairs[key]
            row, seed = slot["row"], slot["seed"]
            if not slot.get("base") or not slot.get("new"):
                print(f"{row.name} seed {seed} missing a side")
                continue
            identity = (row.name, seed, str(slot["folder"]))
            if identity in seen:
                continue
            seen[identity] = True
            base = side_metrics(slot["folder"], f"{row.name}-{seed}-base")
            candidate = side_metrics(slot["folder"], f"{row.name}-{seed}-new")
            row_misses = judge(candidate, base, row)
            text = verdict_text(row, candidate, base, row_misses)
            print(format_row(row, base, candidate, row_misses), flush=True)
            verdicts.append(text)
            if text.startswith("MISS"):
                missed.append(f"{row.name} seed {seed}")
            if tripwire_hit(candidate, base, row):
                seeds = trips.setdefault(row.name, [])
                if seed not in seeds:
                    seeds.append(seed)
    for name in sorted(trips):
        count = len(trips[name])
        if cross_seed_miss(count):
            print(f"MISS tripwire {name} ({count} paired seeds)")
            missed.append(f"{name} tripwire")
    passed, row_missed, held = tally(verdicts)
    print(f"{passed} passed, {row_missed + sum(1 for name in trips if cross_seed_miss(len(trips[name])))} missed, {held} held")
    return missed


def self_test():
    base = side_metrics(FIXTURE, "high-rtt-2m-1-base")
    new = side_metrics(FIXTURE, "high-rtt-2m-1-new")
    # Trimmed from the round-2 2 Mbit/s, 560 ms pair. Base never leaves Compact.
    # The candidate commits off Compact and 0.65 Mbit/s, then rolls the 1.25 pulse back.
    # 2 Mbit/s is 8× Compact, inside the band, and the base is clean, so this row must trial.
    fixture_row = Row("fixture-2m-560", 2.0, 560, 36, "link", 8.0)
    below_2x = next(row for row in default_rows() if row.name == "compact-1.1x")
    at_2x = next(row for row in default_rows() if row.name == "compact-2x")
    kf8 = next(row for row in default_rows() if row.name == "compact-2x-kf8")
    excluded = next(row for row in default_rows() if row.name == "link-2m-800")
    assert base["trials"] == [], base["trials"]
    assert base["failed"] == 0 and base["frames"] > 100 and base["p50"] > 0
    outcomes = [item[4] for item in new["trials"]]
    assert outcomes == ["commit", "commit", "rollback"], outcomes
    assert [(item[1], item[2]) for item in new["trials"]] == [
        (250_000, 812_500), (650_000, 1_562_500), (1_250_000, 3_125_000)]
    assert new["failed"] == 1 and new["frames"] == 841 and base["frames"] == 520
    # One withheld-frame episode follows the first commit and sits outside the rollback
    # window. The commit owns it. The failed trial's window is empty.
    assert new["stale_drops"] == 0 and new["withheld"] == 0 and new["below"] == []
    assert len(new["episodes"]) == 1 and new["episodes"][0][2] == 9, new["episodes"]
    assert new["withheld_run"] == 9 and new["stale_run"] == 0 and new["below_run"] == []
    assert base["episodes"] == [] and base["clean_s"] >= CLEAN_RUN_S, base["clean_s"]
    assert base["withheld_run"] == 0 and base["stale_run"] == 0 and base["below_run"] == []
    assert abs(base["p50"] - 286.64) < 0.001, base["p50"]
    assert abs(new["p50"] - 300.435) < 0.001, new["p50"]
    assert abs(new["peak_fail"] - 558.538) < 0.001, new["peak_fail"]
    assert judge(new, base, fixture_row) == [], judge(new, base, fixture_row)
    louder = dict(new, peak_fail=base["p50"] + PEAK_SLACK_MS + 1)
    assert any(item.startswith("peak-fail") for item in judge(louder, base, fixture_row))
    assert any(item.startswith("stale") for item in judge(dict(new, stale_drops=2), base, fixture_row))
    assert any(item.startswith("withheld") for item in judge(dict(new, withheld=1), base, fixture_row))
    assert any(item.startswith("below") for item in judge(dict(new, below=[(1.0, 250000)]), base, fixture_row))
    assert any(item.startswith("median") for item in judge(
        dict(new, p50=base["p50"] + MEDIAN_SLACK_MS + 1), base, fixture_row))
    assert trial_counts(new) == (2, 1, 0)
    # The base trace scored as the candidate never starts a trial. Below 2× that passes.
    no_trial = base
    assert no_trial["trials"] == [] and trial_counts(no_trial) == (0, 0, 0)
    assert judge(no_trial, base, below_2x) == []
    assert "pass no-trial" in format_row(below_2x, base, no_trial, [])
    # Window fields are not the whole-run gates. Filling them must not fail a row with no rollback.
    stuffed = dict(no_trial, stale_drops=4, withheld=4, below=[(1.0, 250_000)])
    assert judge(stuffed, base, below_2x) == []
    # A clean base does not use a withheld-frame budget. Episodes do the work.
    assert judge(dict(no_trial, withheld_out=100, withheld_run=100), base, below_2x) == []
    assert any(item.startswith("stale") for item in judge(dict(no_trial, stale_out=1), base, below_2x))
    assert any(item.startswith("below") for item in judge(
        dict(no_trial, below_out=[(1.0, 250_000)]), base, below_2x))
    # 0.275 Mbit/s scales the slack to 30/0.275 ms, so +16 is inside it.
    # Just over that scaled limit still misses.
    assert not any(item.startswith("median") for item in judge(
        dict(no_trial, p50=base["p50"] + MEDIAN_SLACK_MS + 1), base, below_2x))
    assert any(item.startswith("median") for item in judge(
        dict(no_trial, p50=base["p50"] + median_slack(below_2x) + 0.1), base, below_2x))
    # 1.625 Mbit/s allows 30/1.625 = 18.46 ms. 2.5 Mbit/s stays on the 15 ms floor.
    at_1625 = Row("median-1.625", 1.625, 560, 75, "rung125", 1.3)
    at_25 = Row("median-2.5", 2.5, 560, 75, "rung125", 2.0)
    assert median_slack(at_1625) == MEDIAN_LINK_MS / 1.625
    assert abs(median_slack(at_1625) - 18.46153846153846) < 1e-9
    assert abs(median_slack(Row("median-1.7", 1.7, 560, 1, "rung125", None)) - (MEDIAN_LINK_MS / 1.7)) < 1e-9
    assert abs(median_slack(Row("median-1.375", 1.375, 560, 1, "rung125", 1.1)) - (MEDIAN_LINK_MS / 1.375)) < 1e-9
    assert median_slack(fixture_row) == MEDIAN_SLACK_MS
    assert median_slack(at_25) == MEDIAN_SLACK_MS
    assert judge(dict(new, p50=base["p50"] + 17.2), base, at_1625) == []
    assert [item.split()[0] for item in judge(dict(new, p50=base["p50"] + 18.6), base, at_1625)] == ["median"]
    assert [item.split()[0] for item in judge(dict(new, p50=base["p50"] + 15.1), base, at_25)] == ["median"]
    assert judge(dict(new, p50=base["p50"] + 15.0), base, at_25) == []
    # The fixture base is clean for well more than 8 s, so 2× with no trial misses.
    assert judge(no_trial, base, at_2x) == ["no-trial-at-2x"]
    assert judge(no_trial, base, kf8) == ["no-trial-at-2x"], judge(no_trial, base, kf8)
    short = dict(base, clean_s=CLEAN_RUN_S - 1)
    assert judge(no_trial, short, at_2x) == [], judge(no_trial, short, at_2x)
    assert verdict_text(at_2x, no_trial, short, []) == "skip harness-limit"
    assert judge(no_trial, short, kf8) == []
    assert verdict_text(kf8, no_trial, short, []) == "skip harness-limit"
    assert tally(["pass", "skip harness-limit", "tripwire, needs 3 seeds", "MISS episode 23.33"]) == (1, 1, 2)
    assert judge(new, base, excluded) == ["trial-outside-band"]
    assert judge(no_trial, base, excluded) == []
    assert "pass excluded band" in format_row(excluded, base, no_trial, [])
    assert in_trial_band(Row("floor", 1.0, TRIAL_FLOOR_MS, 1, "compact", 2.0))
    assert in_trial_band(Row("ceiling", 1.0, TRIAL_CEILING_MS, 1, "compact", 2.0))
    assert not in_trial_band(Row("under", 1.0, TRIAL_FLOOR_MS - 1, 1, "compact", 2.0))
    assert not in_trial_band(Row("over", 1.0, TRIAL_CEILING_MS + 1, 1, "compact", 2.0))
    assert "recovery" not in table_header()
    # Two commits, two owned episodes, 21 withheld frames. The old +15 frame rule missed this.
    two_commits = [
        (1.059, 250_000, 15), (8.288, 812_500, 15), (8.744, 250_000, 15), (9.307, 650_000, 24),
        (18.654, 1_562_500, 24), (19.115, 650_000, 24), (19.685, 1_250_000, 30),
    ]
    one_commit = two_commits[:4]

    def synth(targets, wait_lines):
        ticks = [(float(i) + 0.05, 0, 0) for i in range(40)]
        ticks.extend((when, count, 0) for when, count in wait_lines)
        ticks.sort()
        frames = [(when, 290.0) for when, _count, _dropped in ticks]
        return metrics_of(targets, frames, wait_lines, [], [], ticks)

    healthy = synth(two_commits, [(10.34, 9), (21.0, 12)])
    assert [item[4] for item in healthy["trials"]] == ["commit", "commit"], healthy["trials"]
    assert judge(healthy, base, fixture_row) == [], judge(healthy, base, fixture_row)
    # One commit plus a second episode at 23.33 s. That is the compact-4x shape.
    stray = synth(one_commit, [(10.34, 9), (23.33, 13)])
    assert [item[4] for item in stray["trials"]] == ["commit"], stray["trials"]
    assert judge(stray, base, fixture_row) == ["episode 23.33"], judge(stray, base, fixture_row)
    # The fixture's rollback stays. A stale drop and a downstep after its window still miss.
    targets, frames, waits, drops, stale, ticks = load_logs(FIXTURE, "high-rtt-2m-1-new")
    found = trials(targets)
    assert found[-1][4] == "rollback"
    injected_at = round(found[-1][3] + TRIAL_PAD[1] + 1.1, 3)
    mutated = metrics_of(
        sorted(targets + [(injected_at, 250_000, 30)]),
        frames, waits, drops + [(injected_at + 0.4, 1)], stale, ticks)
    assert mutated["failed"] == 1, mutated["trials"]
    mutation = judge(mutated, base, fixture_row)
    assert [item.split()[0] for item in mutation] == ["stale", "below"], mutation
    # A pulse that returns, then another pulse inside 3 s, is raised. The fixture's
    # 0.53 s pair (45.284 then 46.212) was labeled rollback. A pulse 16 s later stays one.
    raised = trials([
        (40.0, 2_500_000, 30),
        (45.284, 5_082_606, 30), (45.678, 2_500_000, 30),
        (46.212, 7_000_000, 30), (46.678, 2_500_000, 30),
        (63.0, 8_000_000, 30), (63.4, 2_500_000, 30),
    ])
    assert [item[4] for item in raised] == ["raised", "rollback", "rollback"], raised
    assert trial_counts({"trials": raised}) == (0, 2, 1)
    # The follow-up pulse promotes 3.5 s after the first pulse ended, so the first
    # is raised and the second, whose own promotion is inside 3 s, commits.
    followed = trials([
        (0.0, 250_000, 15),
        (7.0, 812_500, 15), (8.5, 250_000, 15),
        (9.2, 910_000, 15), (9.7, 250_000, 15),
        (12.0, 650_000, 24),
    ])
    assert [item[4] for item in followed] == ["raised", "commit"], followed
    # Tripwire: under the limit passes. One seed over is held. Three seeds over miss.
    dirty = dict(base, episodes=[(1.0, 5.0, 200)], withheld_out=200, clean_s=3)
    quiet = dict(no_trial, episodes=[(1.0, 5.0, 200)], withheld_out=200, trials=[])
    assert not tripwire_hit(quiet, dirty, below_2x)
    assert judge(quiet, dirty, below_2x) == []
    assert verdict_text(below_2x, quiet, dirty, []) == "pass no-trial"
    over = dict(quiet, withheld_out=tripwire_limit(200) + 1)
    assert tripwire_hit(over, dirty, below_2x)
    assert judge(over, dirty, below_2x) == []
    assert verdict_text(below_2x, over, dirty, []) == "tripwire, needs 3 seeds"
    assert not cross_seed_miss(1) and not cross_seed_miss(2)
    assert cross_seed_miss(3) and cross_seed_miss(4)
    assert not cross_seed_miss(sum([True, False, False]))
    # The 8 KB keyframe has to be the one the harness sees. Its default is 562500,
    # and value() keeps the first --kf, so the mobile default is dropped.
    assert kf8.kf == KF8_BYTES and kf8.mbps == 0.5 and kf8.rtt_ms == 560 and kf8.ratio == 2.0
    module = load_mobile_net()
    host = f"--follow-targets --kf {kf8.kf}"
    case = module.Case(kf8.name, kf8.seconds, f"--rate-mbps {rate_text(kf8.mbps)} --delay-ms {kf8.rtt_ms}", host)
    args = module.launch_args(case)
    assert args[args.index("--kf") + 1] == "8000", args
    assert "562500" not in args
    plain = module.launch_args(module.Case("plain", 1, "--rate-mbps 1 --delay-ms 80"))
    assert plain[plain.index("--kf") + 1] == "562500"
    assert parse_stem("compact-2x-kf8-1-new")[:2] == (kf8, 1)
    assert parse_stem("compact-2x-1-base")[0].name == "compact-2x"
    assert parse_stem("compact-4x-3-base")[0].name == "compact-4x"
    assert parse_stem("link-2m-800-1-new")[0].name == "link-2m-800"
    assert parse_stem("rung125-1.3x-2-base")[0].name == "rung125-1.3x"
    assert parse_stem("high-rtt-2m-1-base") is None
    same = Path(os.environ.get("TMPDIR", "/tmp")) / f"upstep-install-{os.getpid()}"
    if same.exists():
        raise SystemExit(f"upstep-sweep: self-test path already exists: {same}")
    harness = same / "base" / ".build" / "release" / "Harness"
    harness.parent.mkdir(parents=True)
    harness.write_bytes(b"harness-bytes")
    install_harness(harness, same, "base")
    assert harness.is_file() and not harness.is_symlink(), harness
    assert harness.read_bytes() == b"harness-bytes"
    other = same / "elsewhere" / "Harness"
    other.parent.mkdir()
    other.write_bytes(b"other-bytes")
    install_harness(other, same, "new")
    installed = same / "new" / ".build" / "release" / "Harness"
    assert installed.is_symlink() and installed.resolve() == other.resolve()
    assert installed.read_bytes() == b"other-bytes"
    import shutil
    shutil.rmtree(same)
    print("installing a harness onto itself leaves the binary in place")
    over_wait = int(tripwire_limit(200) + 1)

    def write_pair(folder, seed, base_wait, new_wait):
        folder.mkdir(parents=True, exist_ok=True)
        device = "00:00:00.000 device: connected 1 at\n"
        row = "compact-1.1x"

        def host(wait):
            return (f"00:00:01.000 [1s] net.waitKey {wait}\n"
                    "00:00:01.000 Targets: 250000 bit/s 15 fps\n")

        (folder / f"{row}-{seed}-base.host.log").write_text(host(base_wait))
        (folder / f"{row}-{seed}-base.device.txt").write_text(device)
        (folder / f"{row}-{seed}-new.host.log").write_text(host(new_wait))
        (folder / f"{row}-{seed}-new.device.txt").write_text(device)

    copies_root = same.parent / f"upstep-seeds-{os.getpid()}"
    copies = [copies_root / f"copy-{i}" for i in range(3)]
    for folder in copies:
        write_pair(folder, 1, 200, over_wait)
    copy_misses = score_dirs(copies)
    assert not any("tripwire" in item for item in copy_misses), copy_misses
    distinct = [copies_root / f"seed-{seed}" for seed in (1, 2, 3)]
    for seed, folder in zip((1, 2, 3), distinct):
        write_pair(folder, seed, 200, over_wait)
    distinct_misses = score_dirs(distinct)
    assert any(item.endswith("tripwire") for item in distinct_misses), distinct_misses
    shutil.rmtree(copies_root)
    print("three copies of seed 1 stay held; seeds 1, 2 and 3 miss")
    print("self-test passed")
    print(f"fixture base p50 {base['p50']:.3f} frames {base['frames']} clean {base['clean_s']}; "
          f"new p50 {new['p50']:.3f} peakFail {new['peak_fail']:.3f} "
          f"frames {new['frames']} trials {outcomes} episodes {new['episodes']}")
    print("no-trial row (base trace scored as new, below 2×) passed")
    print("excluded band (no trial at 800 ms) passed")
    print("two owned episodes (21 withheld frames) passed")
    print("unattributed episode at 23.33 s missed")
    print("mutation outside a rolled-back trial missed: " + ", ".join(mutation))
    print("raised pulse followed within 3 s is inconclusive; a pulse 16 s later stays a rollback")
    print("skip harness-limit is held; three tripwire seeds miss; one does not")
    print(f"compact-2x-kf8 asks for --kf {KF8_BYTES}")
    print("median at 1.625 Mbit/s passes +17.2 ms and misses +18.6 ms; at 2.5 Mbit/s +15.1 ms misses")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--score", type=Path, action="append", help="score saved logs in DIR; repeat to pool seeds")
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
    if args.score:
        missed = score_dirs(args.score)
        if missed:
            raise SystemExit(1)
        return
    if args.out is None:
        parser.error("--out is required unless --self-test or --score")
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
