# Capture a Galaxy pinch for frame-time evidence

Read-only capture of what the mirror draws while a human pinches on the
Galaxy. No input is injected: `adb shell input` is never used, because the
question is how the real touch stream is drawn, not how a synthetic one is.
Nothing here changes the Mac's stream rate.

The scripted version of this protocol is
[appshare-pinch-acceptance.md](appshare-pinch-acceptance.md)
(`scripts/pinch-capture.sh` + `scripts/pinch-analyze.py`): it captures
before/after around the gesture and scores the result, without resetting
stats or clearing logcat.

## Before you start

- A build with the live mirror path on (`AppShareMirrorLiveEnabled`), Mac and
  Galaxy paired, a window shared and its picture visible.
- The Galaxy on its highest motion smoothness setting (Settings > Display >
  Motion smoothness), battery saver off, auto-brightness off, nothing else in
  the foreground.
- USB debugging on and `adb devices` showing the device.
- Know the package: `adb shell pm list packages | grep appshare`
  (`dev.appshare.android.debug` for the Home Release profile).

## Capture

1. Reset the frame stats:
   `adb shell dumpsys gfxinfo <pkg> reset`
2. Clear and start logcat in one terminal (read-only):
   `adb logcat -c && adb logcat -v monotonic -s Choreographer:* SurfaceFlinger:* > pinch.log`
3. A person pinches in and out over the mirrored picture for about ten
   seconds, several spread-and-close cycles.
4. Stop logcat (Ctrl-C), then dump immediately:
   `adb shell dumpsys gfxinfo <pkg> framestats > framestats.txt`
5. Record the display state next to it:
   `adb shell dumpsys display > display.txt` and
   `adb shell dumpsys SurfaceFlinger --list | grep -i appshare` to find the
   layer, then `adb shell dumpsys SurfaceFlinger --latency <layer> > latency.txt`.
6. Repeat three times. The reset-to-dump window is the pinch, so no frame has
   to be tagged afterwards.

## Reading the dump

`framestats.txt` has a CSV block after `---PROFILEDATA---`. One row per drawn
frame; the columns that matter are `Flags`, `IntendedVsync` and
`FrameCompleted` (nanoseconds). `Flags == 1` marks a frame that missed its
vsync. The interval between consecutive `IntendedVsync` values is the draw
cadence, and `FrameCompleted - IntendedVsync` is the frame's cost:

```sh
python3 - framestats.txt <<'PY'
import sys
rows = [line.strip().split(',') for line in open(sys.argv[1])
        if line[:1].isdigit() or line.startswith('Flags')]
header = rows[0]
flags_i, vsync_i, done_i = (header.index(name) for name in
                            ('Flags', 'IntendedVsync', 'FrameCompleted'))
last = None
for row in rows[1:]:
    flags, vsync, done = int(row[flags_i]), int(row[vsync_i]), int(row[done_i])
    gap = 0.0 if last is None else (vsync - last) / 1e6
    last = vsync
    print(f"flags={flags} frame_ms={(done - vsync) / 1e6:.2f} gap_ms={gap:.2f}")
PY
```

(The same numbers can be fed to `FrameTimeHistogram` in
`apps/mobile/modules/appshare-mirror/android/src/test`.)

## What proves the fix

The pinch window is the only traffic in the dump, so compare distributions,
not averages:

- **Before (30 Hz transform cadence, 60 Hz panel vote):** the app draws at the
  60 fps video cadence, about 16.7 ms per frame. Consecutive frames show the
  same picture for stretches of two or more frames, `FrameCompleted -
  IntendedVsync` sits near 16 ms at p95, and the display's active mode in
  `display.txt` is 60 Hz while the fingers move. The latency dump is 60 Hz.
- **After (matrix applied once per display frame, panel at max refresh):** while the fingers
  move, the draw interval histogram peaks at one panel frame (8.33 ms on a
  120 Hz panel), p95 of `FrameCompleted - IntendedVsync` stays under 8.4 ms,
  fewer than 5% of frames carry `Flags == 1`, and no frame exceeds 16.7 ms.
  The active display mode is the panel's maximum during the gesture and back
  to its idle rate after it.
- **What must not change:** the Mac still streams at 60 fps. The video
  texture updates at 60, but the transform redraws at the panel rate. The
  kind 9 viewport still carries `fps = 60`; if the stream rate changed too,
  the capture is measuring the Mac, not the Galaxy.

One dump is not proof: take three, and keep the "before" build's dumps next to
the "after" ones from the same device and settings.
