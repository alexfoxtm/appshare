# Offline Galaxy checker

Save the phone log while running the scripted Galaxy test, then read it offline:

```sh
adb logcat -v threadtime | tee galaxy.log     # during the test; Ctrl-C when done
node scripts/offline-galaxy-acceptance/main.ts galaxy.log \
  --stop 21:17:35-21:17:45 --overload 21:18:05-21:18:15
```

Mark each deliberate phase with its start and end time: `--stop` for a Stop you did on purpose, `--overload` for a deliberate sustained overload. The checker only reads the `AppShareHevc` `sync loss <label>` and `AppShareMirror` `control withdrawal <label>` markers (labels come from the current Android source) plus their timestamps; extra detail fields are accepted and ignored, and nothing else from the log is ever printed.

| Verdict              | Meaning                                                                                                                                                                                           |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `STILL BROKEN`       | Control stopped for decoder loss during normal use (outside a marked phase). Both timestamps and the gap are printed when a backlog loss precedes it within the window (default 5 s, `--window`). |
| `FIXED FOR THIS RUN` | Every marked phase is evidenced (a Stop for the `--stop` phase, a backlog loss for `--overload`), control was held at least once, and no decoder stop happened outside a marked phase.            |
| `NOT TESTED`         | Nothing to prove: empty or truncated log, no marker lines, an unrecognized label (another build), a marked phase without its marker, or no phases given. Missing evidence is never a pass.        |

Exit codes: `0` fixed, `1` still broken, `2` not tested, `3` bad arguments or unreadable file. `--json` prints the report as JSON. Tests: `node --test scripts/offline-galaxy-acceptance/checker.node-test.ts`.
