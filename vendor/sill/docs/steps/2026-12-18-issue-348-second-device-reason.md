**A second device is refused with a reason, and every Client left says why (2026-12-18, branch `issue-348-second-device-reason` from `mac/0.7.0` at 99ec71de).**

## What

Issue #348 (part of #337). While one device held the Mac's one window share, or the pick that
starts it, a second device's hello was followed by `Client left` in 7–10 ms with no explanation:
the second got a list offering no viewer modes and hung up itself. The installed Mac 0.7.5 (385)
does not contain this.

- The second device's hello is now refused with kind 22 `windowBusy`, a message the device shows
  ("This Mac is already sharing a window with another device. Stop that share, then connect
  here.") and no reconnect. The first session is never touched.
- `WindowPickerGate.refusesHello` holds the rule (pure): only a single-window hello, not a
  Terminal consent link, when another device owns a window pick/share or the scoped share. A
  Mirror owner is not a window owner: the second device is still offered Mirror, and the
  same-device Mirror handover runs as usual instead of being preempted.
- Every `Client left` line now ends with a departure: `rejected: …`, `replaced: …` or
  `closed by the client`. The Mac marks a refusal/goodbye, the Mirror handover marks the older
  connection replaced, and an EOF or read error from the device marks it closed by the client;
  anything the Mac closes without another mark is rejected.

## Decisions

- `windowBusy` is a new goodbye reason, not `busy`: the device's `busy` words say "already serving
  8 devices" and ignore the message. A reason it does not know makes it show the Mac's message
  with no reconnect (GoodbyePolicy), which also works on installed 0.7.5 (406) devices.
- Two devices may still be connected and list their pickers at once; only the device holding the
  share (or its pick) blocks the second, as WindowPickerBroker's rule already says.
- A Terminal consent link is independent of the window slot, so it is never refused by this.
- A Mirror owner keeps its handover: refusing the second device as if it were a second window
  share ended a multi-viewer Mirror and preempted the same-device handover the departure log
  marks replaced. The refusal now follows what `offeredViewerModes` would offer.

## Verified

- `swift build` (SillHostCore) succeeds.
- `Tests/checks/run-all.sh scoped-share goodbye compatibility window-picker`: all pass.
- `Tests/checks/window-picker/run.sh --mutants`: 20 of 20 mutants caught, including four new ones
  for `refusesHello` (second device not asked, terminal refused, Mirror owner refused, only when
  both).

## Untested for Noah

- No real-device run: the installed Mac 0.7.5 (385) does not contain the commit, and this task did
  not drive a device. The second-device goodbye and the new Client left words are proven by the
  build and the pure check only.
