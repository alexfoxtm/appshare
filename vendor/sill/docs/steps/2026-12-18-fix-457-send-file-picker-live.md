**Send File's device picker follows devices connecting and leaving while it is open (2026-12-18, branch `fix/457-send-file-picker-live` from `mac/0.7.0` at 7a30e5df).**

## What

Issue #457: with Send File… open and no device connected, the picker's list was read only
in `onAppear` and by Refresh. A device that connected (or disconnected) while the window
stayed open did not show up until Refresh, and a device that left kept its row selectable,
so Choose File… could send to a gone connection. Settings › Devices already shows live
"Connected now", so the two Mac windows disagreed.

- `SendFileRecipientPicker` now re-reads `coordinator.fileTransferRecipients` every second
  while its window is open (`.onReceive` on a `Timer.publish` in `.common` mode), through
  the same `refresh()` the Refresh button uses. Refresh stays as a manual fallback.
- `refresh()` keeps `PickerRetention` semantics: a still-listed selection stays, a vanished
  one clears (Choose File… disables), and a sole device is preselected only on the first
  look. It writes state only when the IDs, labels or selection differ, so a second with no
  device change changes nothing.
- The empty state no longer says "then click Refresh": it just asks for a paired device
  that supports file receiving.

## Decisions

- A 1 s timer rather than the status snapshot the Devices pane observes: the device is
  registered (and the snapshot updated) before its hello is read, so the list's real change
  (the hello that says it receives files) can come with no snapshot change after it; the
  issue allows the timer when no exact signal is exposed. It also covers disconnect,
  revocation, lock and route changes with one mechanism.
- `.common` run-loop mode, like the status menu's own refresh timer, so the beat keeps
  going while the device pop-up is open.
- `PickerRetention` is untouched: the first look still may preselect a sole device; later
  looks never do.

## Verified

- `swift build` (the whole Mac package) succeeds.
- `Tests/checks/run-all.sh picker-choice picker-cards window-picker file-transfer`: all pass.
  `picker-choice` gained a live case (a list that changes after the first look: an exact
  pick survives, a late sole device is listed but not preselected, a leaving device clears
  the pick) and source checks that Send File re-reads while open and its empty state does
  not ask for Refresh.

## Untested for Noah

- No device was used: an actual connect/disconnect with the window open was not exercised;
  the build and the pure checks are the evidence. The 1 s timer was not timed against a real
  device.
