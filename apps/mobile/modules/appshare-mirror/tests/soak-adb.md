# Galaxy reconnect soak: device-log helper (read-only)

The JVM soak (`MirrorReconnectSoakTest`, run with `tests/run-soak.sh`)
proves the reconnect owner under virtual time: one live link per cycle, the
5-attempt budget, no duplicate session/socket, no inherited input, no leaked
timers, and a manual Stop that ends everything. This helper covers the other
half: what a real Galaxy and Mac SAW during a real path loss. It captures
only; the OWNER toggles the network by hand.

## Read-only guarantee

`soak-galaxy-capture.sh` uses exactly two adb verbs:

- `adb devices` / `adb get-state` (list, to fail fast with no device),
- `adb logcat -v threadtime <tag filters>` (stream read into a local file).

It never runs `svc`, `settings put`, `am start/stop`, `input keyevent`,
`logcat -c`, installs, uninstalls, or anything that changes radio, system, or
app state. Review it: it is ~60 lines. The analyzer
(`soak-galaxy-analyze.sh`) only reads the capture file.

## Procedure

1. Connect the Galaxy over adb; check `adb devices -l`.
2. Start the capture on the Mac:

   ```sh
   apps/mobile/modules/appshare-mirror/tests/soak-galaxy-capture.sh --out /tmp/soak1
   ```

3. On the Galaxy (OWNER side), repeat per cycle: turn Wi-Fi off, wait for the
   app to show reconnecting, turn Wi-Fi back on (or drop/restore the
   Tailscale path the same way). Aim for ~10 calm cycles; leave each restored
   link up ~35 s so the 30 s stable window resets the attempt budget, exactly
   like the JVM soak does.
4. Ctrl-C the capture when done. It prints the analysis command:

   ```sh
   apps/mobile/modules/appshare-mirror/tests/soak-galaxy-analyze.sh /tmp/soak1/galaxy-reconnect-<stamp>.log
   ```

## What the analyzer reports

- Phase counts: `reconnecting`, `connected`, terminal reasons
  (`networkLost`, `userDisconnected`, `refused`, `metered`).
- Every attempt number seen, with PASS when the max stays within the
  5-attempt policy budget and FLAG otherwise.
- First/last reconnect lines, so you can confirm the soak window is the one
  you toggled (and nothing else reconnected in the background).

## Mac side (also read-only)

The iOS module in this repo emits no `os_log`; connection state crosses to
JS as `onConnectionStateChanged` (`phase: reconnecting/connected/closed`,
`attempt`, `reason`). To line the Mac up with the Galaxy capture, filter the
Mac app's logs for that event name (Console.app search, or
`log show --predicate 'eventMessage CONTAINS "onConnectionStateChanged"'`
for a sysdiagnose-style store you already hold) over the same wall-clock
window as the capture file's first/last timestamps.

## What device logs cannot prove

Log lines are events, not sockets. A capture can prove the attempt budget and
the terminal reason per cycle; it cannot count live links, duplicate dials, or
leaked timers. Those stay with the JVM soak, which owns its fake transport
and asserts them after every one of its 50 cycles.
