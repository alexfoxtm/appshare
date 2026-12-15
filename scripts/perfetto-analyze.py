#!/usr/bin/env python3
"""Per-app frame stats for the AppShare vs TwinDesk zoom comparison.

Two input modes:

1. CSV mode (always available, no extra tools):
     python3 scripts/perfetto-analyze.py zoom_appshare_live_r1.csv
     python3 scripts/perfetto-analyze.py run.csv --expected-csv expected.csv

   CSV schema (matches the columns of the actual_frame_timeline_slice queries in
   docs/perfetto-zoom-compare.md; also what trace_processor_shell -q prints):
     layer_name,ts,dur,jank_type,present_type
   ts/dur are integer nanoseconds. jank_type is "None" (any case) or empty for a
   clean frame. present_type is optional and may be empty. Extra columns are ignored.
   Produce the CSV from a .pftrace with trace_processor_shell (see --explain) or
   from the Perfetto UI ("Query (SQL)" -> "Download as CSV").

2. Trace mode (needs trace_processor_shell on PATH):
     python3 scripts/perfetto-analyze.py zoom_appshare_live_r1.pftrace
   Runs the bundled FrameTimeline queries against the trace and analyzes the result
   exactly like a CSV. Without trace_processor_shell it prints install instructions.

Output per app: frame count, jank count, p50/p95/max frame duration, dropped
frames (only with --expected-csv), and the top jank types.

Percentiles use linear interpolation, the same method as
scripts/analyze_framestats.py in the zoom-compare folder.
"""

import argparse
import csv
import shutil
import subprocess
import sys
import tempfile
from collections import Counter
from pathlib import Path

KNOWN_APPS = ("appshare", "twindesk")

ACTUAL_QUERY = """\
SELECT layer_name, ts, dur, jank_type, present_type
FROM actual_frame_timeline_slice
{where}
ORDER BY layer_name, ts;
"""

# Same columns as ACTUAL_QUERY so load_csv can parse either timeline's export.
EXPECTED_QUERY = """\
SELECT layer_name, ts, dur, jank_type
FROM expected_frame_timeline_slice
{where}
ORDER BY layer_name, ts;
"""


def percentile(values, p):
    if not values:
        return None
    ordered = sorted(values)
    rank = (p / 100.0) * (len(ordered) - 1)
    lo = int(rank)
    hi = min(lo + 1, len(ordered) - 1)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (rank - lo)


def app_of(layer_name):
    lowered = layer_name.lower()
    for app in KNOWN_APPS:
        if app in lowered:
            return app
    return layer_name


def is_jank(jank_type):
    return bool(jank_type and jank_type.strip().lower() != "none")


def load_csv(path):
    """Return list of row dicts with keys layer_name, ts, dur, jank_type, present_type."""
    rows = []
    with open(path, newline="", encoding="utf-8") as handle:
        reader = csv.DictReader(handle)
        if reader.fieldnames is None:
            raise ValueError(f"{path}: empty file, no header row")
        missing = {"layer_name", "ts", "dur", "jank_type"} - set(reader.fieldnames or [])
        if missing:
            raise ValueError(f"{path}: missing required columns: {sorted(missing)}")
        for lineno, record in enumerate(reader, start=2):
            try:
                rows.append(
                    {
                        "layer_name": (record.get("layer_name") or "").strip(),
                        "ts": int(float(record["ts"])),
                        "dur": int(float(record["dur"])),
                        "jank_type": (record.get("jank_type") or "").strip(),
                        "present_type": (record.get("present_type") or "").strip(),
                    }
                )
            except (TypeError, ValueError):
                raise ValueError(f"{path}:{lineno}: bad ts/dur values: {record!r}")
    return [r for r in rows if r["layer_name"]]


def where_clause(matches):
    if not matches:
        return ""
    escaped = [m.replace("'", "''") for m in matches]
    likes = " OR ".join(f"layer_name LIKE '%{e}%'" for e in escaped)
    return f"WHERE {likes}"


def run_trace_processor_query(tp_bin, trace, sql):
    with tempfile.NamedTemporaryFile("w", suffix=".sql", delete=False) as handle:
        handle.write(sql)
        sql_path = handle.name
    try:
        proc = subprocess.run(
            [tp_bin, "-q", sql_path, str(trace)],
            capture_output=True,
            text=True,
            timeout=300,
        )
    finally:
        Path(sql_path).unlink(missing_ok=True)
    if proc.returncode != 0:
        raise RuntimeError(f"trace_processor_shell failed: {proc.stderr.strip()[:500]}")
    return proc.stdout


def stats_for_frames(frames):
    durations_ms = [f["dur"] / 1e6 for f in frames]
    janky = [f for f in frames if is_jank(f["jank_type"])]
    jank_types = Counter(f["jank_type"] for f in janky)
    return {
        "frames": len(frames),
        "jank": len(janky),
        "jank_pct": 100.0 * len(janky) / len(frames) if frames else 0.0,
        "p50_ms": percentile(durations_ms, 50),
        "p95_ms": percentile(durations_ms, 95),
        "max_ms": max(durations_ms) if durations_ms else None,
        "top_jank_types": jank_types.most_common(5),
    }


def analyze(actual_rows, expected_rows=None, matches=()):
    groups = {}
    for row in actual_rows:
        if matches and not any(m.lower() in row["layer_name"].lower() for m in matches):
            continue
        groups.setdefault(app_of(row["layer_name"]), []).append(row)
    expected_counts = Counter()
    if expected_rows:
        for row in expected_rows:
            if matches and not any(m.lower() in row["layer_name"].lower() for m in matches):
                continue
            expected_counts[app_of(row["layer_name"])] += 1
    report = {}
    for app in sorted(groups):
        entry = stats_for_frames(groups[app])
        if expected_rows is not None:
            entry["dropped"] = max(0, expected_counts.get(app, 0) - entry["frames"])
        else:
            entry["dropped"] = None
        report[app] = entry
    return report


def fmt_ms(value):
    return "n/a" if value is None else f"{value:.2f} ms"


def print_text(report, expected_given):
    if not report:
        print("no frames matched (check --match filters and layer names)")
        return
    for app, entry in report.items():
        print(f"== {app}")
        print(f"   frames: {entry['frames']}")
        print(f"   jank: {entry['jank']}/{entry['frames']} ({entry['jank_pct']:.1f}%)")
        print(
            f"   frame duration  p50: {fmt_ms(entry['p50_ms'])}"
            f"  p95: {fmt_ms(entry['p95_ms'])}"
            f"  max: {fmt_ms(entry['max_ms'])}"
        )
        if expected_given:
            print(f"   dropped frames (expected - actual): {entry['dropped']}")
        else:
            print("   dropped frames: n/a (pass --expected-csv for expected-vs-actual)")
        if entry["top_jank_types"]:
            print("   top jank types:")
            for jank_type, count in entry["top_jank_types"]:
                print(f"     {jank_type}: {count}")
        else:
            print("   top jank types: none (no jank)")
        print()


def explain_and_exit():
    print(
        "trace_processor_shell was not found on PATH, so this .pftrace cannot be\n"
        "parsed here. Options:\n"
        "  1. Download trace_processor_shell for your host OS from\n"
        "     https://perfetto.dev/docs/contributing/build-instructions\n"
        "     (prebuilt binaries are published per release; put it on PATH and\n"
        "     re-run this script with the .pftrace).\n"
        "  2. Open the .pftrace in https://ui.perfetto.dev -> Query (SQL), run the\n"
        "     actual_frame_timeline_slice queries from docs/perfetto-zoom-compare.md,\n"
        "     'Download as CSV', then run:\n"
        "       python3 scripts/perfetto-analyze.py <exported>.csv\n"
        "  3. Use --explain-csv to print the CSV schema this script accepts."
    )
    return 2


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("input", help=".csv export or .pftrace trace file")
    parser.add_argument("--expected-csv", default=None,
                        help="CSV export of expected_frame_timeline_slice (for dropped frames)")
    parser.add_argument("--match", action="append", default=[],
                        help="only include layers whose name contains SUBSTR (repeatable)")
    parser.add_argument("--json", action="store_true", help="emit JSON instead of text")
    parser.add_argument("--explain-csv", action="store_true",
                        help="print the accepted CSV schema and exit")
    args = parser.parse_args(argv)

    if args.explain_csv:
        print("layer_name,ts,dur,jank_type,present_type")
        print("(ts/dur: integer nanoseconds; jank_type 'None'/empty = clean frame)")
        return 0

    input_path = Path(args.input)
    if not input_path.is_file():
        print(f"error: input not found: {input_path}", file=sys.stderr)
        return 2

    if input_path.suffix.lower() == ".csv":
        try:
            actual_rows = load_csv(input_path)
        except ValueError as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 2
        expected_rows = None
        if args.expected_csv:
            try:
                expected_rows = load_csv(args.expected_csv)
            except ValueError as exc:
                print(f"error: {exc}", file=sys.stderr)
                return 2
    else:
        tp_bin = shutil.which("trace_processor_shell")
        if tp_bin is None:
            return explain_and_exit()
        where = where_clause(args.match)
        try:
            actual_rows = load_csv_text(
                run_trace_processor_query(tp_bin, input_path, ACTUAL_QUERY.format(where=where))
            )
            expected_rows = None
            if args.expected_csv:
                expected_rows = load_csv(args.expected_csv)
            elif not args.match:
                # Dropped frames need the expected timeline; fetch it when unfiltered.
                expected_rows = load_csv_text(
                    run_trace_processor_query(
                        tp_bin, input_path, EXPECTED_QUERY.format(where=where))
                )
        except (RuntimeError, ValueError) as exc:
            print(f"error: {exc}", file=sys.stderr)
            return 2

    report = analyze(actual_rows, expected_rows, tuple(args.match))
    if not report:
        if not actual_rows:
            reason = f"{input_path.name} has no frame rows"
        elif args.match:
            reason = f"no frame rows matched --match {', '.join(args.match)}"
        else:
            reason = "no frame rows matched"
        print(f"no frames matched: {reason} (check --match filters and layer names)")
        return 1

    if args.json:
        import json

        print(json.dumps(report, indent=2, default=str))
    else:
        print_text(report, expected_rows is not None)
    return 0


def load_csv_text(text):
    """Parse trace_processor_shell CSV stdout with load_csv (via a temp file)."""
    if not text.strip():
        # trace_processor_shell prints nothing when a query returns zero rows.
        return []
    with tempfile.NamedTemporaryFile("w", suffix=".csv", delete=False) as handle:
        handle.write(text)
        tmp = handle.name
    try:
        return load_csv(tmp)
    finally:
        Path(tmp).unlink(missing_ok=True)


if __name__ == "__main__":
    raise SystemExit(main())
