# Score a Galaxy pinch capture

`scripts/pinch-capture.sh` records what the mirror draws around one human
pinch on the Galaxy, and `scripts/pinch-analyze.py` turns the dump into the
PASS/FAIL table from [appshare-pinch-capture.md](appshare-pinch-capture.md).
The capture is read-only on the device: it runs only `dumpsys`, `logcat -d`,
`getprop`, `settings get` and `date`. It never resets gfxinfo stats, never
clears logcat and never injects input -- the pinch is your fingers.

## Before you start

- Mac and Galaxy paired, a window shared, the picture visible and live on the
  mirror stage, and the screen where pinch-to-zoom applies on top.
- Galaxy on its highest motion smoothness setting, battery saver off,
  auto-brightness off, nothing else animating in the foreground.
- USB debugging on and the device visible:

  ```sh
  adb devices -l
  ```

  The Galaxy is `192.168.4.222:5555` in this setup; use whatever serial adb
  prints.
- The app package: `dev.appshare.android.debug` for the Home Release profile
  (`adb shell pm list packages | grep appshare`).

## Capture

Run from the repository root:

```sh
scripts/pinch-capture.sh -s 192.168.4.222:5555 -l galaxy
```

Options: `-p PACKAGE` (default `dev.appshare.android.debug`), `-o OUT_ROOT`
(default `$HOME/orca/tmp/appshare-pinch-captures`), `-l LABEL` (directory
suffix).

The script prints the preparation notes, then:

1. Press **Enter** to capture the BEFORE state. Nothing has to be reset; the
   pre-pinch dump is what later separates pinch frames from older ones in the
   ring buffer.
2. Perform the pinch on the mirrored picture, midpoint roughly fixed:
   two fingers 2-3 cm apart, spread to about twice the spacing over ~1 s,
   pause ~0.3 s, close back over ~1 s; repeat 4-6 times without lifting, then
   lift. Start pinching immediately after the BEFORE capture.
3. Press **Enter** immediately after lifting your fingers. The AFTER
   framestats dump is taken first because it is the evidence that decays
   fastest.

Do not touch the Mac during the capture. One run writes:

```text
<OUT_ROOT>/<UTC timestamp>-<label>/
  capture-meta.txt                    serial, package, build, device clock
  framestats-before.txt               dumpsys gfxinfo <pkg> framestats
  framestats-after.txt                the pinch window
  gfxinfo-before.txt / -after.txt      summary counters
  surfaceflinger-latency-before.txt / -after.txt   panel refresh period
  logcat-before.txt / -after.txt       logcat -d -v threadtime -s AppShareMirror:I
```

## Analyze

```sh
scripts/pinch-analyze.py "$HOME/orca/tmp/appshare-pinch-captures/<dir>"
```

The analyzer also accepts a single framestats file, with `--logcat`,
`--before`, `--surfaceflinger` and `--meta` to point at the other dumps when
they are not siblings.

Exit code: 0 all rows pass, 1 a row failed, 2 the capture is unreadable.

### What it measures

The pinch window is every frame intended after the last frame of the
pre-pinch dump (`IntendedVsync` is on the same monotonic clock as the
frames). Without `gfxinfo reset`, the framestats ring buffer still holds
frames from before the gesture, so they are dropped instead of being scored.

| Row | Definition | Threshold |
| --- | --- | --- |
| p95 frame cost | `FrameCompleted - IntendedVsync`, nearest-rank p95 | < 8.4 ms |
| flagged frames | rows with a nonzero HWUI `Flags` bitmask | < 5% |
| max frame cost | worst `FrameCompleted - IntendedVsync` | <= 16.7 ms |
| panel refresh | mode of the per-frame `FrameInterval` column | = panel max (default 120 Hz, `--refresh`) |
| stream fps | `1 / median(IntendedVsync delta)`: the frames the phone still produced during the pinch | >= 55 (the 60 fps stream is not coalesced to 30 Hz) |

The first four are the smoothness thresholds. `stream fps` catches the old
30 Hz behaviour: the Mac keeps sending 60 fps, but the old view only drew a
new picture when the 30 Hz viewport event went out, so the median cadence
collapses to ~30. The Mac-side send rate itself is not visible from adb; the
phone's pre-pinch draw cadence is printed as a detail line, and it is not the
Mac stream rate.

Capture validity is reported below the thresholds:

- **frames in window** -- at least 60 frames; a shorter pinch does not flush
  the ~120 frame buffer.
- **pinch log** -- a `cap.pinch` line from this pinch. The line is emitted per
  stroke with `samples= apply= emit= coalesced= maxUs= totalUs=`; a line older
  than `--stale-after` (default 180 s) before the capture is stale and does
  not count.

`panel refresh` reads the per-frame `FrameInterval`, not a summary: Samsung
can drop the panel to 60 Hz under touch/idle, and that must not be mistaken
for app-side coalescing. The SurfaceFlinger period is printed next to it, but
it is read after the gesture and may already be back at the idle rate.

## After the capture

- Keep the capture directory with the build it measured; record the APK SHA
  and the picture/pane size next to it when comparing builds.
- Take at least three captures, alternating old and new builds, and keep the
  one warm-up stroke out. One dump is not proof.
- If the analyzer reports an empty window, the pinch was too short to flush
  the buffer or the package was wrong. If it reports the panel at 60 Hz,
  re-run: the panel dropped, not the app.

## Tests

The analyzer's tests build on the fixtures under
`scripts/fixtures/pinch-analyze/`:

```sh
python3 scripts/test-pinch-analyze.py
```
