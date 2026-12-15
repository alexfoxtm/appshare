# Perfetto zoom-smoothness harness: AppShare vs TwinDesk (Galaxy)

Scripted capture + analysis for the pinch-zoom comparison on the Galaxy SM-F976U
(adb serial `192.168.4.222:5555`, `/system/bin/perfetto` v54). Human fingers do all
pinches, app switching and fold/unfold; scripts only capture and analyze.

Lane rules (this harness never, under any flag):
- no input injection (`input tap/swipe/keyevent`, `am start`, app foregrounding),
- no settings changes (`settings put`, `svc`, `cmd ...`),
- no counter resets (`dumpsys gfxinfo <pkg> reset` is a documented *human* step).

`/data/local/tmp` is not writable by the perfetto process on this device, so every
capture streams the trace to the Mac over stdout (`perfetto -o -`); nothing is
written on-device.

## Files

| File | Purpose |
|---|---|
| `scripts/galaxy-perfetto.sh` | Capture: validates the device/config, streams a `--seconds N` trace for `--app <pkg>` to a timestamped `.pftrace` on the Mac |
| `scripts/galaxy-perfetto.cfg` | Vendored copy of the zoom-compare `perfetto.cfg` (FrameTimeline + SF frame/layers + ftrace gfx/view/input/wm); the script rewrites only `duration_ms` |
| `scripts/perfetto-analyze.py` | Analysis: per-app frame stats (jank count, p50/p95/max duration, dropped frames, top jank types) from a CSV export, or directly from a `.pftrace` when `trace_processor_shell` is installed |
| `scripts/test-perfetto-analyze.py` | Unit tests (`python3 scripts/test-perfetto-analyze.py`) |
| `scripts/jank-gate.py` | CI gate: applies the jank budgets (p95 < 8.4 ms, flagged < 5%, max ≤ 16.7 ms, dropped-frame budget) to a frame-timeline CSV or framestats dump, prints a PASS/FAIL table, exits 0/1; `--baseline` fails on regressions past tolerance |
| `scripts/test-jank-gate.py` | Unit tests (`python3 scripts/test-jank-gate.py`) |
| `scripts/fixtures/perfetto/` | Synthetic `appshare_pinch.csv` / `twindesk_pinch.csv` (+ `appshare_expected.csv`, `empty.csv`) with hand-verified stats |

Packages: AppShare `dev.appshare.android.debug`, TwinDesk
`io.github.alexfoxtm.twindesk.android`.

## Exact human steps for one pinch run

`SCEN` is `static` or `live`, `N` is the run number (`r1`, `r2`, …).

1. Open the app with your fingers and open the content:
   - **static**: the same static picture in both apps if possible;
   - **live**: the same live Mac stream in both apps.
   Pinch once to check it responds, then let the app settle ~30 s on first open.
2. Optional, for clean gfxinfo numbers (human only, never scripted — it discards stats):
   `adb -s 192.168.4.222:5555 shell dumpsys gfxinfo <pkg> reset`
3. In a terminal on the Mac, start a 20 s trace (it blocks for 20 s while streaming):
   ```zsh
   scripts/galaxy-perfetto.sh --app <pkg> --seconds 20 --scenario <static|live> --run r<N>
   # e.g. AppShare live r1:
   scripts/galaxy-perfetto.sh --app dev.appshare.android.debug --seconds 20 --scenario live --run r1
   # e.g. TwinDesk static r2:
   scripts/galaxy-perfetto.sh --app io.github.alexfoxtm.twindesk.android --seconds 20 --scenario static --run r2
   ```
   Output: `zoom_<app>_<scenario>_<run>_<timestamp>.pftrace` in the current directory
   (override with `--out-dir`; the zoom-compare folder is a good home).
4. ~2 s after it prints `tracing`, pinch **in and out 4–6 times** (~2 s per cycle),
   keeping the same fingers on the same area of the content. Do not touch anything
   else until the trace ends.
5. Immediately after the trace ends, capture the framestats rolling buffer:
   ```zsh
   adb -s 192.168.4.222:5555 shell dumpsys gfxinfo <pkg> framestats > gfxinfo_<app>_<scen>_r<N>.txt
   ```
6. Optional, while the app is still foreground — SurfaceFlinger present history:
   ```zsh
   adb -s 192.168.4.222:5555 shell dumpsys SurfaceFlinger --list | grep -i <app|twindesk>
   adb -s 192.168.4.222:5555 shell dumpsys SurfaceFlinger --latency "<layer>" > sf_latency_<app>_<scen>_r<N>.txt
   ```

Run matrix: both apps × both scenarios (`static`, `live`), ≥2 runs per cell,
alternating which app goes first per run to cancel warm-up bias.

## Fold/unfold test (per app, fingers only)

1. Live stream playing, zoomed in clearly (~2x). Record "before":
   `dumpsys display | grep -E 'mCurrentLayout|state ON'`, `exec-out screencap -p`,
   `shell pidof <pkg>`.
2. Optionally start a 40 s trace first (`--seconds 40`), then **fold**, then **unfold**.
3. Record "after" the same way, plus framestats. Report: zoom kept? session kept?
   same pid (no restart)? display before → after (inner id 0 vs cover id 1)?

## Analysis

CSV exports (from the Perfetto UI "Download as CSV" or
`trace_processor_shell -q query.sql trace.pftrace`) use the schema
`layer_name,ts,dur,jank_type,present_type` (ns integers; `None`/empty = clean).
The accepted queries live in `scripts/perfetto-analyze.py` (`ACTUAL_QUERY` /
`EXPECTED_QUERY`) and mirror `actual/expected_frame_timeline_slice`.

```zsh
# Needs trace_processor_shell on PATH, else prints install/CSV-export instructions:
python3 scripts/perfetto-analyze.py zoom_appshare_live_r1_*.pftrace
# CSV mode (always works):
python3 scripts/perfetto-analyze.py frames.csv --expected-csv expected.csv
python3 scripts/perfetto-analyze.py frames.csv --match appshare --json
# Fixture demo (expected values are asserted in the unit tests):
python3 scripts/perfetto-analyze.py scripts/fixtures/perfetto/appshare_pinch.csv \
  --expected-csv scripts/fixtures/perfetto/appshare_expected.csv
```

Per app it prints: frame count, jank count (%), p50/p95/max frame duration,
dropped frames (expected − actual; needs `--expected-csv`), and top jank types.
Percentiles use linear interpolation, same as the gfxinfo analyzer.

## Jank gate (CI)

`scripts/jank-gate.py` applies the budgets from
`docs/operations/appshare-pinch-capture.md` ("What proves the fix") to either
input: p95 < 8.4 ms, flagged share (jank rows, or framestats `Flags != 0`) <
5%, no frame > 16.7 ms, and dropped frames ≤ `--max-dropped` (default 0, needs
`--expected-csv`). It prints a PASS/FAIL table and exits 0/1 (2 on bad input).
`--baseline` (a metrics JSON from `--save-baseline`) additionally fails the
run when p95 / flagged share / max regress past the baseline by more than the
`--tolerance-*` deltas, even if the absolute budgets still pass.

```zsh
python3 scripts/jank-gate.py frames.csv --expected-csv expected.csv
python3 scripts/jank-gate.py framestats.txt --baseline good.json
python3 scripts/jank-gate.py smooth.csv --save-baseline good.json
```

## Results template

Per run (percentiles in ms; "dropped" = expected − actual):

```
| app      | scenario | run | frame p50 | p95 | max | jank | dropped | top jank types | notes |
|----------|----------|-----|-----------|-----|-----|------|---------|----------------|-------|
| appshare | static   | r1  |           |     |     |      |         |                |       |
| appshare | live     | r1  |           |     |     |      |         |                |       |
| twindesk | static   | r1  |           |     |     |      |         |                |       |
| twindesk | live     | r1  |           |     |     |      |         |                |       |
```
