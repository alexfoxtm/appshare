#!/usr/bin/env python3
"""Score one Galaxy pinch capture against the acceptance thresholds.

Reads the files written by ``scripts/pinch-capture.sh`` -- an
``dumpsys gfxinfo <pkg> framestats`` dump taken right after a human pinch,
optionally the pre-pinch dump, the ``AppShareMirror`` logcat and the
SurfaceFlinger latency dump from the same directory -- and prints a
PASS/FAIL table:

  p95 frame cost   < 8.4 ms
  flagged frames   < 5%        (rows with a nonzero HWUI Flags bitmask)
  max frame cost   <= 16.7 ms
  panel refresh    = the panel's maximum (default 120 Hz), read from the
                     per-frame FrameInterval column, not from a summary
  stream fps       >= 55       (the 60 fps stream is still delivered at 60+
                     during the pinch, i.e. frames are not coalesced to
                     30 Hz; the Mac-side send rate is not visible from adb)

A second table reports capture validity: enough frames in the pinch window
and a ``cap.pinch`` line fresh enough to belong to this pinch.

The pinch window is the frames intended after the last frame of the
pre-pinch dump: without ``gfxinfo reset`` (the capture never resets stats)
the framestats ring buffer can still hold frames from before the gesture.

Exit codes: 0 every row passed, 1 a row failed, 2 the capture is unreadable.
"""

from __future__ import annotations

import argparse
import math
import re
import statistics
import sys
from collections import Counter
from dataclasses import dataclass, replace
from datetime import datetime, timedelta
from pathlib import Path
from typing import Dict, List, Mapping, Optional, Sequence

PROFILEDATA_MARKER = "---PROFILEDATA---"

DEFAULT_REFRESH_HZ = 120.0
STREAM_FPS_FLOOR = 55.0
P95_LIMIT_MS = 8.4
FLAGGED_LIMIT = 0.05
MAX_FRAME_LIMIT_MS = 16.7
MIN_WINDOW_FRAMES = 60
DEFAULT_STALE_AFTER_S = 180.0
MAX_CADENCE_SLOT = 8
PANEL_TOLERANCE = 0.01


class CaptureError(ValueError):
    """The capture is unreadable or holds no usable frames."""


@dataclass(frozen=True)
class Frame:
    intended_ns: int
    completed_ns: int
    flags: int
    interval_ns: int

    @property
    def cost_ns(self) -> int:
        return self.completed_ns - self.intended_ns


@dataclass(frozen=True)
class Cadence:
    slots: Mapping[int, int]
    mode_slot: Optional[int]
    mode_share: float
    fps_median: Optional[float]
    fps_span: Optional[float]


@dataclass(frozen=True)
class PinchLine:
    timestamp: datetime
    samples: int
    applies: int
    emits: int
    coalesced: int
    max_us: int
    total_us: int


@dataclass(frozen=True)
class Check:
    group: str
    name: str
    value: str
    threshold: str
    ok: Optional[bool]


@dataclass(frozen=True)
class Report:
    capture: str
    checks: Sequence[Check]
    details: Sequence[str]

    @property
    def passed(self) -> bool:
        return all(check.ok is True for check in self.checks)


@dataclass(frozen=True)
class CaptureFiles:
    framestats: Path
    before: Optional[Path] = None
    logcat: Optional[Path] = None
    surfaceflinger: Optional[Path] = None
    meta: Optional[Path] = None


# --------------------------------------------------------------------------
# Reading


def _read(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError as error:
        raise CaptureError(f"cannot read {path}: {error}") from error


def _int(value: str) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return 0


def parse_framestats(text: str) -> List[Frame]:
    """Parse every ``---PROFILEDATA---`` CSV block, by header name.

    Android versions add and reorder columns (the Galaxy also ends each row
    with a trailing comma), so a fixed index would silently read the wrong
    field.
    """
    frames: List[Frame] = []
    header: Optional[List[str]] = None
    inside = False
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith(PROFILEDATA_MARKER):
            inside = not inside
            header = None
            continue
        if not inside or not line:
            continue
        fields = [field.strip() for field in line.split(",")]
        if header is None:
            header = fields
            continue
        row = dict(zip(header, fields))
        if "Flags" not in row:
            continue
        intended = _int(row.get("IntendedVsync", ""))
        completed = _int(row.get("FrameCompleted", ""))
        if intended <= 0 or completed <= intended:
            continue
        frames.append(
            Frame(
                intended_ns=intended,
                completed_ns=completed,
                flags=_int(row.get("Flags", "")),
                interval_ns=_int(row.get("FrameInterval", "")),
            )
        )
    return frames


def parse_meta(text: str) -> Dict[str, str]:
    meta: Dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        meta[key.strip()] = value.strip()
    return meta


_PINCH_TAG = "AppShareMirror"
_PINCH_FIELDS = (
    ("samples", r"samples=(\d+)"),
    ("apply", r"apply=(\d+)"),
    ("emit", r"emit=(\d+)"),
    ("coalesced", r"coalesced=(\d+)"),
    ("maxUs", r"maxUs=(\d+)"),
    ("totalUs", r"totalUs=(\d+)"),
)


def parse_pinch_log(text: str) -> List[PinchLine]:
    """Pick the ``cap.pinch`` lines out of a threadtime logcat dump."""
    timestamp = re.compile(r"^(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)(?:\.(\d+))?\s")
    fields = {name: re.compile(pattern) for name, pattern in _PINCH_FIELDS}
    lines: List[PinchLine] = []
    for raw in text.splitlines():
        match = timestamp.match(raw)
        if not match or _PINCH_TAG not in raw or "cap.pinch." not in raw:
            continue
        message = raw[raw.index("cap.pinch.") :]
        values = {}
        for name, pattern in fields.items():
            found = pattern.search(message)
            if not found:
                break
            values[name] = int(found.group(1))
        else:
            month, day, hour, minute, second, fraction = match.groups()
            micro = int((fraction or "0").ljust(6, "0")[:6])
            stamp = datetime(2000, int(month), int(day), int(hour), int(minute), int(second), micro)
            lines.append(
                PinchLine(
                    timestamp=stamp,
                    samples=values["samples"],
                    applies=values["apply"],
                    emits=values["emit"],
                    coalesced=values["coalesced"],
                    max_us=values["maxUs"],
                    total_us=values["totalUs"],
                )
            )
    return lines


def _pick(
    directory: Path,
    preferred: Sequence[str],
    pattern: Optional[str],
    exclude: Sequence[str] = (),
) -> Optional[Path]:
    for name in preferred:
        candidate = directory / name
        if candidate.is_file():
            return candidate
    if pattern is None:
        return None
    matches = sorted(
        path
        for path in directory.glob(pattern)
        if path.is_file() and not any(word in path.name for word in exclude)
    )
    return matches[0] if matches else None


def resolve_capture(path: Path) -> CaptureFiles:
    """Accept a capture directory or a single framestats file."""
    path = path.expanduser()
    if path.is_dir():
        directory = path
        framestats = _pick(
            directory,
            ("framestats-after.txt", "framestats.txt"),
            "framestats*",
            exclude=("before",),
        )
    elif path.is_file():
        directory = path.parent
        framestats = path
    else:
        raise CaptureError(f"{path} does not exist")
    if framestats is None:
        raise CaptureError(f"no framestats dump in {directory}")
    return CaptureFiles(
        framestats=framestats,
        before=_pick(directory, ("framestats-before.txt",), None),
        logcat=_pick(directory, ("logcat-after.txt", "logcat.txt"), "logcat*"),
        surfaceflinger=_pick(directory, ("surfaceflinger-latency-after.txt",), "surfaceflinger*"),
        meta=_pick(directory, ("capture-meta.txt",), None),
    )


# --------------------------------------------------------------------------
# Metrics


def percentile(values: Sequence[float], q: float) -> float:
    """Nearest-rank percentile, the definition the capture protocol uses."""
    if not values:
        raise CaptureError("no values for a percentile")
    ordered = sorted(values)
    rank = math.ceil(q / 100 * len(ordered)) - 1
    return ordered[min(len(ordered) - 1, max(0, rank))]


def cadence(frames: Sequence[Frame], period_ns: float) -> Cadence:
    starts = [frame.intended_ns for frame in frames]
    deltas = [later - earlier for earlier, later in zip(starts, starts[1:]) if later > earlier]
    if not deltas:
        return Cadence({}, None, 0.0, None, None)
    slots = Counter(
        min(MAX_CADENCE_SLOT, max(1, round(delta / period_ns))) for delta in deltas
    )
    mode_slot, mode_count = slots.most_common(1)[0]
    median_delta = statistics.median(deltas)
    span_ns = starts[-1] - starts[0]
    return Cadence(
        slots=dict(sorted(slots.items())),
        mode_slot=mode_slot,
        mode_share=mode_count / len(deltas),
        fps_median=1e9 / median_delta if median_delta else None,
        fps_span=(len(starts) - 1) * 1e9 / span_ns if span_ns > 0 else None,
    )


def _panel_period_ns(frames: Sequence[Frame], surfaceflinger: Optional[Path]) -> Optional[int]:
    intervals = Counter(frame.interval_ns for frame in frames if frame.interval_ns > 0)
    if intervals:
        return intervals.most_common(1)[0][0]
    if surfaceflinger is not None:
        for raw in _read(surfaceflinger).splitlines():
            line = raw.strip()
            if line.isdigit():
                return int(line)
    return None


def _surfaceflinger_period_ns(surfaceflinger: Optional[Path]) -> Optional[int]:
    if surfaceflinger is None:
        return None
    for raw in _read(surfaceflinger).splitlines():
        line = raw.strip()
        if line.isdigit():
            return int(line)
    return None


def _fps(frames: Sequence[Frame]) -> Optional[float]:
    starts = [frame.intended_ns for frame in frames]
    deltas = [later - earlier for earlier, later in zip(starts, starts[1:]) if later > earlier]
    return 1e9 / statistics.median(deltas) if deltas else None


def _device_now(meta: Mapping[str, str]) -> Optional[datetime]:
    for key in ("device_now_after", "device_now_before"):
        if key in meta:
            try:
                # The logcat format has no year; a fixed one keeps both sides equal.
                return datetime.strptime("2000-" + meta[key], "%Y-%m-%d %H:%M:%S")
            except ValueError:
                continue
    return None


def _age_seconds(log_time: datetime, now: datetime) -> float:
    """Seconds from ``log_time`` to ``now``; both are device local time."""
    candidate = log_time
    while (candidate - now).days < -180:
        candidate = candidate + timedelta(days=365)
    while (candidate - now).days > 180:
        candidate = candidate - timedelta(days=365)
    return (now - candidate).total_seconds()


# --------------------------------------------------------------------------
# Analysis


def analyze_capture(
    path: Path,
    *,
    logcat: Optional[Path] = None,
    before: Optional[Path] = None,
    surfaceflinger: Optional[Path] = None,
    meta: Optional[Path] = None,
    refresh_hz: float = DEFAULT_REFRESH_HZ,
    stale_after_s: float = DEFAULT_STALE_AFTER_S,
) -> Report:
    if refresh_hz <= 0:
        raise CaptureError("--refresh must be positive")
    files = resolve_capture(path)
    if logcat is not None:
        files = replace(files, logcat=logcat)
    if before is not None:
        files = replace(files, before=before)
    if surfaceflinger is not None:
        files = replace(files, surfaceflinger=surfaceflinger)
    if meta is not None:
        files = replace(files, meta=meta)

    period_ns = 1e9 / refresh_hz
    all_frames = parse_framestats(_read(files.framestats))
    if not all_frames:
        raise CaptureError(f"no usable frames in {files.framestats}")

    before_frames = parse_framestats(_read(files.before)) if files.before is not None else []
    window_start = max(frame.intended_ns for frame in before_frames) if before_frames else None
    frames = [
        frame for frame in all_frames if window_start is None or frame.intended_ns > window_start
    ]
    if not frames:
        raise CaptureError(
            "no frames after the pre-pinch dump: pinch long enough to flush the "
            "~120 frame framestats buffer, or capture the wrong package"
        )

    meta_values = parse_meta(_read(files.meta)) if files.meta is not None else {}

    costs_ms = [frame.cost_ns / 1e6 for frame in frames]
    p50_ms = percentile(costs_ms, 50)
    p95_ms = percentile(costs_ms, 95)
    max_ms = max(costs_ms)
    flagged = sum(1 for frame in frames if frame.flags != 0)
    flagged_share = flagged / len(frames)

    run = cadence(frames, period_ns)

    panel_ns = _panel_period_ns(frames, files.surfaceflinger)
    panel_hz = 1e9 / panel_ns if panel_ns else None
    surfaceflinger_ns = _surfaceflinger_period_ns(files.surfaceflinger)

    fps = run.fps_median
    fps_before = _fps(before_frames)

    pinch_lines = parse_pinch_log(_read(files.logcat)) if files.logcat is not None else []

    checks: List[Check] = [
        Check(
            "threshold",
            "p95 frame cost",
            f"{p95_ms:.2f} ms",
            f"< {P95_LIMIT_MS} ms",
            p95_ms < P95_LIMIT_MS,
        ),
        Check(
            "threshold",
            "flagged frames",
            f"{flagged}/{len(frames)} ({flagged_share:.1%})",
            f"< {FLAGGED_LIMIT:.0%}",
            flagged_share < FLAGGED_LIMIT,
        ),
        Check(
            "threshold",
            "max frame cost",
            f"{max_ms:.2f} ms",
            f"<= {MAX_FRAME_LIMIT_MS} ms",
            max_ms <= MAX_FRAME_LIMIT_MS,
        ),
        Check(
            "threshold",
            "panel refresh",
            f"{panel_hz:.1f} Hz" if panel_hz else "not measured",
            f"= max {refresh_hz:.0f} Hz",
            None
            if panel_hz is None
            else abs(panel_hz - refresh_hz) / refresh_hz <= PANEL_TOLERANCE,
        ),
        Check(
            "threshold",
            "stream fps",
            f"{fps:.1f} (median cadence)" if fps is not None else "not measured",
            ">= 55 (60 fps stream)",
            None if fps is None else fps >= STREAM_FPS_FLOOR,
        ),
        Check(
            "validity",
            "frames in window",
            str(len(frames)),
            f">= {MIN_WINDOW_FRAMES}",
            len(frames) >= MIN_WINDOW_FRAMES,
        ),
    ]

    device_now = _device_now(meta_values)
    if files.logcat is None:
        checks.append(
            Check("validity", "pinch log", "not captured", "a fresh cap.pinch line", None)
        )
    elif not pinch_lines:
        checks.append(
            Check("validity", "pinch log", "no cap.pinch line", "a fresh cap.pinch line", False)
        )
    else:
        newest = max(pinch_lines, key=lambda line: line.timestamp)
        samples = sum(line.samples for line in pinch_lines)
        applies = sum(line.applies for line in pinch_lines)
        emits = sum(line.emits for line in pinch_lines)
        coalesced = sum(line.coalesced for line in pinch_lines)
        max_us = max(line.max_us for line in pinch_lines)
        total_us = sum(line.total_us for line in pinch_lines)
        summary = (
            f"{len(pinch_lines)} line(s) samples={samples} apply={applies} emit={emits} "
            f"coalesced={coalesced} maxUs={max_us} totalUs={total_us}"
        )
        if device_now is None:
            checks.append(
                Check("validity", "pinch log", summary, "fresh within a capture", None)
            )
        else:
            age = _age_seconds(newest.timestamp, device_now)
            fresh = -5.0 <= age <= stale_after_s
            checks.append(
                Check(
                    "validity",
                    "pinch log",
                    f"{newest.timestamp:%m-%d %H:%M:%S} ({age:.0f} s before capture); {summary}",
                    f"fresh within {stale_after_s:.0f} s",
                    fresh,
                )
            )

    details = [
        f"frames: {len(frames)} in window, {len(all_frames)} in buffer"
        + (
            f"; window starts after IntendedVsync {window_start} ns"
            if window_start is not None
            else "; no pre-pinch dump, whole buffer used"
        ),
        f"cost ms: p50={p50_ms:.2f} p95={p95_ms:.2f} max={max_ms:.2f}",
    ]
    if run.mode_slot is None:
        details.append("cadence: no consecutive frames")
    else:
        line = f"cadence: slots {run.slots} mode={run.mode_slot} ({run.mode_share:.1%})"
        if run.fps_median is not None and run.fps_span is not None:
            line += f" fps median={run.fps_median:.1f} span={run.fps_span:.1f}"
        details.append(line)
    frame_interval = f"{panel_ns} ns ({panel_hz:.1f} Hz)" if panel_ns else "not present"
    surfaceflinger = (
        f"{surfaceflinger_ns} ns ({1e9 / surfaceflinger_ns:.1f} Hz)"
        if surfaceflinger_ns
        else "not present"
    )
    details.append(
        f"panel: FrameInterval {frame_interval}; SurfaceFlinger {surfaceflinger} "
        "(SurfaceFlinger is read after the gesture and may already be at idle)"
    )
    if pinch_lines:
        newest = max(pinch_lines, key=lambda line: line.timestamp)
        details.append(
            f"pinch log newest {newest.timestamp:%m-%d %H:%M:%S}: samples={newest.samples} "
            f"apply={newest.applies} emit={newest.emits} coalesced={newest.coalesced} "
            f"maxUs={newest.max_us} totalUs={newest.total_us}"
        )
    if fps_before is not None:
        details.append(
            f"pre-pinch cadence {fps_before:.1f} fps (the Mac stream going in; "
            "60 fps is the documented rate)"
        )

    return Report(capture=str(files.framestats), checks=checks, details=details)


# --------------------------------------------------------------------------
# Output


def _mark(ok: Optional[bool]) -> str:
    return "PASS" if ok is True else "FAIL" if ok is False else "N/A "


def format_report(report: Report) -> str:
    lines = [f"Pinch capture: {report.capture}", ""]
    groups = (
        ("threshold", "Smoothness thresholds (docs/operations/appshare-pinch-capture.md)"),
        ("validity", "Capture validity"),
    )
    for key, title in groups:
        lines.append(title)
        for check in (c for c in report.checks if c.group == key):
            lines.append(
                f"[{_mark(check.ok)}] {check.name:<17} {check.value:<62} {check.threshold}"
            )
        lines.append("")
    lines.append("Detail")
    lines.extend(f"  {detail}" for detail in report.details)
    lines.append("")
    lines.append("Verdict: " + ("PASS" if report.passed else "FAIL"))
    return "\n".join(lines)


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Score one Galaxy pinch capture (see scripts/pinch-capture.sh)."
    )
    parser.add_argument(
        "capture",
        type=Path,
        help="capture directory written by pinch-capture.sh, or a framestats file",
    )
    parser.add_argument("--logcat", type=Path, help="AppShareMirror threadtime log")
    parser.add_argument("--before", type=Path, help="pre-pinch framestats dump")
    parser.add_argument("--surfaceflinger", type=Path, help="SurfaceFlinger --latency dump")
    parser.add_argument("--meta", type=Path, help="capture-meta.txt")
    parser.add_argument(
        "--refresh",
        type=float,
        default=DEFAULT_REFRESH_HZ,
        metavar="HZ",
        help=f"panel maximum refresh rate (default {DEFAULT_REFRESH_HZ:.0f})",
    )
    parser.add_argument(
        "--stale-after",
        type=float,
        default=DEFAULT_STALE_AFTER_S,
        metavar="SECONDS",
        help=f"a cap.pinch line older than this is stale (default {DEFAULT_STALE_AFTER_S:.0f})",
    )
    args = parser.parse_args(argv)
    try:
        report = analyze_capture(
            args.capture,
            logcat=args.logcat,
            before=args.before,
            surfaceflinger=args.surfaceflinger,
            meta=args.meta,
            refresh_hz=args.refresh,
            stale_after_s=args.stale_after,
        )
    except CaptureError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    print(format_report(report))
    return 0 if report.passed else 1


if __name__ == "__main__":
    sys.exit(main())
