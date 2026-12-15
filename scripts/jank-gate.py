#!/usr/bin/env python3
"""CI jank-budget gate for pinch-zoom frame evidence.

Takes either input the harness already produces:

1. Frame-timeline CSV (what scripts/perfetto-analyze.py reads):
     layer_name,ts,dur,jank_type[,present_type]   (ts/dur in nanoseconds;
     jank_type "None"/empty = clean frame)
2. Framestats CSV / dumpsys gfxinfo dump (the rolling buffer captured with
   `adb shell dumpsys gfxinfo <pkg> framestats`): a CSV block with at least
   Flags,IntendedVsync,FrameCompleted. A full dumpsys dump is fine -- only
   the block after ---PROFILEDATA--- is read. Frame cost is
   FrameCompleted - IntendedVsync; a frame with Flags != 0 missed its vsync.
   Records with a nonpositive frame cost or missing framestats fields are
   rejected as bad evidence (exit 2), never counted as fast frames.

Applies the budgets documented in docs/operations/appshare-pinch-capture.md
("What proves the fix"):

  - p95 frame time < 8.4 ms
  - flagged share (jank rows, or Flags != 0) < 5%
  - no frame > 16.7 ms
  - dropped frames (expected - actual, needs --expected-csv) <= --max-dropped

Prints a PASS/FAIL table and exits 0 on pass, 1 on gate failure, 2 on
usage/data errors (same convention as scripts/perfetto-analyze.py).

Baseline mode for CI trending:

  python3 scripts/jank-gate.py run.csv --baseline good.json
  python3 scripts/jank-gate.py run.csv --save-baseline good.json  # refresh

--baseline fails the gate when the run regresses past the saved metrics by
more than the tolerance flags, even if the absolute budgets still pass.
"""

import argparse
import csv
import io
import json
import sys
from pathlib import Path

EXIT_OK = 0
EXIT_GATE_FAILED = 1
EXIT_ERROR = 2

P95_BUDGET_MS = 8.4
FLAGGED_BUDGET_PCT = 5.0
MAX_BUDGET_MS = 16.7
MAX_DROPPED_DEFAULT = 0

TOLERANCE_P95_MS = 0.5
TOLERANCE_FLAGGED_PP = 1.0
TOLERANCE_MAX_MS = 1.0

TIMELINE_REQUIRED = {"layer_name", "ts", "dur", "jank_type"}
FRAMESTATS_REQUIRED = {"Flags", "IntendedVsync", "FrameCompleted"}


def percentile(values, p):
    """Linear-interpolation percentile (same method as perfetto-analyze.py)."""
    if not values:
        return None
    ordered = sorted(values)
    rank = (p / 100.0) * (len(ordered) - 1)
    lo = int(rank)
    hi = min(lo + 1, len(ordered) - 1)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (rank - lo)


def csv_block_lines(path):
    """Return the CSV lines of a framestats dump or plain CSV file.

    A dumpsys gfxinfo dump wraps the CSV block after ---PROFILEDATA---;
    plain CSV files are used whole. In both cases reading stops at the
    closing ---PROFILEDATA--- marker or the first blank line after the
    header.
    """
    text = Path(path).read_text(encoding="utf-8")
    lines = text.splitlines()
    start = 0
    for i, line in enumerate(lines):
        if "---PROFILEDATA---" in line:
            start = i + 1
            break
    block = []
    for line in lines[start:]:
        if "---PROFILEDATA---" in line:
            break
        if not line.strip():
            if block:
                break
            continue
        block.append(line)
    return block


def load_frames(path, matches=()):
    """Return (mode, frames) with frames as [{dur_ms, flagged}]."""
    block = csv_block_lines(path)
    if not block:
        raise ValueError(f"{path}: no CSV content found")
    try:
        reader = csv.DictReader(io.StringIO("\n".join(block) + "\n"))
    except csv.Error as exc:
        raise ValueError(f"{path}: cannot parse CSV: {exc}")
    fieldnames = set(reader.fieldnames or [])
    if TIMELINE_REQUIRED <= fieldnames:
        mode = "frame-timeline"
    elif FRAMESTATS_REQUIRED <= fieldnames:
        mode = "framestats"
    else:
        raise ValueError(
            f"{path}: unrecognized schema {sorted(reader.fieldnames or [])}; "
            "need layer_name,ts,dur,jank_type (frame timeline) or "
            "Flags,IntendedVsync,FrameCompleted (framestats)"
        )
    frames = []
    for lineno, record in enumerate(reader, start=2):
        if mode == "framestats":
            missing = [
                column
                for column in sorted(FRAMESTATS_REQUIRED)
                if not (record.get(column) or "").strip()
            ]
            if missing:
                raise ValueError(
                    f"{path}:{lineno}: incomplete framestats record "
                    f"(missing: {', '.join(missing)})"
                )
        try:
            if mode == "frame-timeline":
                layer = (record.get("layer_name") or "").strip()
                if not layer:
                    continue
                if matches and not any(
                    m.lower() in layer.lower() for m in matches
                ):
                    continue
                dur_ms = int(float(record["dur"])) / 1e6
                jank = (record.get("jank_type") or "").strip()
                flagged = bool(jank and jank.lower() != "none")
            else:
                done = int(float(record["FrameCompleted"]))
                vsync = int(float(record["IntendedVsync"]))
                dur_ms = (done - vsync) / 1e6
                flagged = int(float(record["Flags"])) != 0
        except (TypeError, ValueError):
            raise ValueError(f"{path}:{lineno}: bad numeric values: {record!r}")
        if dur_ms <= 0:
            raise ValueError(
                f"{path}:{lineno}: frame duration must be positive, "
                f"got {dur_ms:.3f} ms"
            )
        frames.append({"dur_ms": dur_ms, "flagged": flagged})
    return mode, frames


def count_expected_rows(path, matches=()):
    """Count rows in an expected-timeline CSV (same schema as actual)."""
    _, rows = load_frames(path, matches)
    return len(rows)


def metrics_for(frames, dropped=None):
    durations = [f["dur_ms"] for f in frames]
    flagged = sum(1 for f in frames if f["flagged"])
    return {
        "frames": len(frames),
        "flagged": flagged,
        "flagged_pct": 100.0 * flagged / len(frames) if frames else 0.0,
        "p50_ms": percentile(durations, 50),
        "p95_ms": percentile(durations, 95),
        "max_ms": max(durations) if durations else None,
        "dropped": dropped,
    }


def fmt_ms(value):
    return "n/a" if value is None else f"{value:.2f} ms"


def fmt_pct(value):
    return "n/a" if value is None else f"{value:.1f}%"


def evaluate(metrics, args):
    """Return a list of check dicts {name, value, budget, passed, skipped}."""
    checks = [
        {
            "name": "p95 frame time",
            "value": fmt_ms(metrics["p95_ms"]),
            "budget": f"< {args.p95_budget:.2f} ms",
            "passed": metrics["p95_ms"] is not None
            and metrics["p95_ms"] < args.p95_budget,
            "skipped": False,
        },
        {
            "name": "flagged share",
            "value": fmt_pct(metrics["flagged_pct"]),
            "budget": f"< {args.flagged_budget:.1f}%",
            "passed": metrics["flagged_pct"] < args.flagged_budget,
            "skipped": False,
        },
        {
            "name": "max frame time",
            "value": fmt_ms(metrics["max_ms"]),
            "budget": f"<= {args.max_budget:.2f} ms",
            "passed": metrics["max_ms"] is not None
            and metrics["max_ms"] <= args.max_budget,
            "skipped": False,
        },
    ]
    if metrics["dropped"] is None:
        checks.append(
            {
                "name": "dropped frames",
                "value": "n/a (no --expected-csv)",
                "budget": f"<= {args.max_dropped}",
                "passed": True,
                "skipped": True,
            }
        )
    else:
        checks.append(
            {
                "name": "dropped frames",
                "value": str(metrics["dropped"]),
                "budget": f"<= {args.max_dropped}",
                "passed": metrics["dropped"] <= args.max_dropped,
                "skipped": False,
            }
        )
    return checks


def load_baseline(path):
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise ValueError(f"{path}: cannot load baseline: {exc}")
    payload = data.get("metrics", data)
    try:
        return {
            "p95_ms": float(payload["p95_ms"]),
            "flagged_pct": float(payload["flagged_pct"]),
            "max_ms": float(payload["max_ms"]),
            "dropped": payload.get("dropped"),
        }
    except (KeyError, TypeError, ValueError):
        raise ValueError(
            f"{path}: baseline needs p95_ms, flagged_pct, max_ms "
            "(and optionally dropped); save one with --save-baseline"
        )


def baseline_checks(metrics, baseline, args):
    """Fail when the run regresses past baseline + tolerance."""
    checks = [
        {
            "name": "p95 vs baseline",
            "value": fmt_ms(metrics["p95_ms"]),
            "budget": f"<= base {baseline['p95_ms']:.2f} + {args.tolerance_p95_ms:.2f} ms",
            "passed": metrics["p95_ms"] is not None
            and metrics["p95_ms"] <= baseline["p95_ms"] + args.tolerance_p95_ms,
            "skipped": False,
        },
        {
            "name": "flagged vs baseline",
            "value": fmt_pct(metrics["flagged_pct"]),
            "budget": (
                f"<= base {baseline['flagged_pct']:.1f} "
                f"+ {args.tolerance_flagged_pp:.1f}pp"
            ),
            "passed": metrics["flagged_pct"]
            <= baseline["flagged_pct"] + args.tolerance_flagged_pp,
            "skipped": False,
        },
        {
            "name": "max vs baseline",
            "value": fmt_ms(metrics["max_ms"]),
            "budget": f"<= base {baseline['max_ms']:.2f} + {args.tolerance_max_ms:.2f} ms",
            "passed": metrics["max_ms"] is not None
            and metrics["max_ms"] <= baseline["max_ms"] + args.tolerance_max_ms,
            "skipped": False,
        },
    ]
    if metrics["dropped"] is not None and baseline.get("dropped") is not None:
        checks.append(
            {
                "name": "dropped vs baseline",
                "value": str(metrics["dropped"]),
                "budget": f"<= base {baseline['dropped']} (no tolerance)",
                "passed": metrics["dropped"] <= baseline["dropped"],
                "skipped": False,
            }
        )
    for check in checks:
        if not check["passed"]:
            check["name"] += " (regression)"
    return checks


def print_table(checks):
    width_name = max([len("check")] + [len(c["name"]) for c in checks])
    width_value = max([len("value")] + [len(c["value"]) for c in checks])
    width_budget = max([len("budget")] + [len(c["budget"]) for c in checks])
    print(
        f"{'check':<{width_name}}  {'value':<{width_value}}  "
        f"{'budget':<{width_budget}}  result"
    )
    print(
        f"{'-' * width_name}  {'-' * width_value}  {'-' * width_budget}  ------"
    )
    for check in checks:
        result = "SKIP" if check["skipped"] else ("PASS" if check["passed"] else "FAIL")
        print(
            f"{check['name']:<{width_name}}  {check['value']:<{width_value}}  "
            f"{check['budget']:<{width_budget}}  {result}"
        )


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("input", help="frame-timeline CSV or framestats CSV/dump")
    parser.add_argument(
        "--expected-csv",
        default=None,
        help="expected-timeline CSV for the dropped-frame budget (timeline mode)",
    )
    parser.add_argument(
        "--match",
        action="append",
        default=[],
        help="timeline mode: only include layers containing SUBSTR (repeatable)",
    )
    parser.add_argument(
        "--baseline",
        default=None,
        metavar="FILE",
        help="saved metrics JSON to compare against (see --save-baseline)",
    )
    parser.add_argument(
        "--save-baseline",
        default=None,
        metavar="FILE",
        help="write this run's metrics JSON to FILE and exit 0",
    )
    parser.add_argument("--json", action="store_true", help="emit JSON instead of text")
    parser.add_argument("--p95-budget", type=float, default=P95_BUDGET_MS)
    parser.add_argument("--flagged-budget", type=float, default=FLAGGED_BUDGET_PCT)
    parser.add_argument("--max-budget", type=float, default=MAX_BUDGET_MS)
    parser.add_argument("--max-dropped", type=int, default=MAX_DROPPED_DEFAULT)
    parser.add_argument(
        "--tolerance-p95-ms", type=float, default=TOLERANCE_P95_MS
    )
    parser.add_argument(
        "--tolerance-flagged-pp", type=float, default=TOLERANCE_FLAGGED_PP
    )
    parser.add_argument(
        "--tolerance-max-ms", type=float, default=TOLERANCE_MAX_MS
    )
    args = parser.parse_args(argv)

    input_path = Path(args.input)
    if not input_path.is_file():
        print(f"error: input not found: {input_path}", file=sys.stderr)
        return EXIT_ERROR
    try:
        mode, frames = load_frames(input_path, tuple(args.match))
    except ValueError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return EXIT_ERROR

    if args.expected_csv and mode != "frame-timeline":
        print(
            "error: --expected-csv needs a frame-timeline input "
            "(framestats dumps carry no expected timeline)",
            file=sys.stderr,
        )
        return EXIT_ERROR
    dropped = None
    if args.expected_csv:
        expected_path = Path(args.expected_csv)
        if not expected_path.is_file():
            print(f"error: input not found: {expected_path}", file=sys.stderr)
            return EXIT_ERROR
        try:
            expected_count = count_expected_rows(expected_path, tuple(args.match))
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return EXIT_ERROR
        dropped = max(0, expected_count - len(frames))

    metrics = metrics_for(frames, dropped)

    if args.save_baseline:
        Path(args.save_baseline).write_text(
            json.dumps({"metrics": metrics}, indent=2) + "\n", encoding="utf-8"
        )
        if not args.json:
            print(f"saved baseline to {args.save_baseline}")
        else:
            print(json.dumps({"metrics": metrics}, indent=2))
        return EXIT_OK

    if not frames:
        print(f"no frames matched in {input_path.name} (nothing to gate)")
        print("Result: FAIL")
        return EXIT_GATE_FAILED

    checks = evaluate(metrics, args)
    if args.baseline:
        try:
            baseline = load_baseline(args.baseline)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return EXIT_ERROR
        checks += baseline_checks(metrics, baseline, args)

    failed = [c for c in checks if not c["skipped"] and not c["passed"]]
    result = "PASS" if not failed else "FAIL"

    if args.json:
        print(json.dumps({"metrics": metrics, "checks": checks, "result": result}, indent=2))
    else:
        print(f"input: {mode} csv ({metrics['frames']} frames)")
        print_table(checks)
        print(f"Result: {result}")
    return EXIT_OK if result == "PASS" else EXIT_GATE_FAILED


if __name__ == "__main__":
    raise SystemExit(main())
