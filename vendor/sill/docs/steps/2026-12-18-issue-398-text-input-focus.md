**The Mac host tells the clients where its text focus is, so the phone keyboard follows it (2026-12-18, branch `issue-398-text-input-focus` from `mac/0.7.0` at e619c3cc).**

## What

Issue #398, the Mac host half (P1). Tapping a text field on the shared Mac screen did not bring
the phone keyboard up; the client had no way to know the Mac's focus had become a text input.
The Mac now watches the focused UI element through Accessibility and sends every client kind
225 `textInputFocus`, debounced:

```json
{"type": "textInputFocus", "editable": true,
 "frame": {"x": 12.5, "y": 80, "width": 240, "height": 22}}
```

- `TextInputFocusWatcher` (Sources/SillHost) observes the frontmost app's
  `kAXFocusedUIElementChangedNotification` and `kAXFocusedWindowChangedNotification`, and follows
  app activation. It runs only while a source streams and the lock allows the pointer, like the
  cursor-shape watcher, and stops with them.
- `TextInputFocusPolicy` (pure) decides what takes text: the issue's roles AXTextField, AXTextArea,
  AXComboBox and AXSearchField, an element macOS marks `AXEditable`, or a terminal app's focused
  view (its group or scroll area around the text). It maps the element's frame into the shared
  display or window's own space - global points top-left, the injector's space, minus the source's
  origin, clipped to it and rounded to 0.1 - and refuses anything off that source. A window share
  also needs the focused element's window to meet the shared window's rectangle, so sheets over it
  count.
- The caret's bounds (`AXBoundsForRange`) are sent when the app gives them, the field's frame
  otherwise: that is what a client keeps above its keyboard.
- Focus leaving text, another display or window, or a source switch sends `editable: false` with
  no frame (never a second `false` in a row): a keyboard that opened automatically closes. A lock
  sends it too through the debouncer's stop, though the locked Mac's gate may hold it back (the
  device already has the locked window list); after the unlock the state is forced out again, so
  a client converges either way. A stream that ends sends it as well, and the next stream's first
  read is always sent: a closing false held by a gate cannot leave a client "editable".
- `TextInputFocusDebouncer` (pure) coalesces a burst to at most one message per 100 ms, newest
  state winning, leading edge first so the keyboard opens at once; well inside the 300 ms the
  issue asks for.

## Decisions

- Kind 225, the next free number after the group capture's 224; older devices map it to
  `.unknown` and skip it, so nothing is negotiated and no old client changes.
- `type` is inside the JSON as agreed with the client half, even though the header's kind already
  names it; the client may read raw JSON.
- The frame is the caret's or field's rectangle in the shared source's own space, not a 0…1
  fraction (kind 207's): the client knows its streamed picture in points.
- Mirror mode is a scoped share too, so `.textInputFocus` joins `ScopedPublication`'s per-grant
  allowlists (single window, mirror, general) and `LockPolicy` withholds it while locked, as it
  does the cursor shape.
- A Mirror can show any display; the source is the primary Mirror capture's bounds
  (`mirrorCapture`), then the active source's rectangle. Only that viewer - the grant's recipient,
  the one that can hold control - is sent hints. A second Mirror viewer runs an independent
  capture, as a spectator whose input the scoped publication refuses: a keyboard hint would open a
  keyboard that types nothing, so it gets one once it is promoted to the primary slot.
- The locked Mac's gate carries no text-focus message (LockPolicy withholds it, as it does the
  cursor shape; the scoped publication's gate refuses everything but the waiting list). The
  `false` at the lock is still offered, and the unlock re-sends, so a client never keeps a
  keyboard it cannot use.
- No client UI changed (the issue's client half is another branch, `write-398-client`).

## Verified

- `Tests/checks/text-input-focus`: the wire (kind 225, exact JSON keys, bounds, round trip), what
  takes text, the frame mapping, the message, and the debounce, with mutants.
- `swift build` (the Mac side) succeeds.
- `Tests/checks/run-all.sh` for the affected checks: compatibility, pointer-control, lock-policy,
  scoped-share, capture-geometry, display-wake and text-input-focus pass.

## Untested for Noah

- No real-device run: the issue's acceptance (the Duo, the iPad and the Galaxy opening the
  keyboard within 300 ms and keeping the caret visible) needs the client half too, and this task
  used no device.
- Which apps report a caret bounds is each app's own; Terminal, iTerm2 and TextEdit were not
  driven here, so the terminal path is the role/editable rule only.
- A second Mirror viewer (an independent capture, a spectator) gets no text-focus hint until it
  is promoted (see Decisions); no device was driven to see its keyboard either way.
- The `false` at a lock may be held by the locked gate; the unlock's re-send is what was reasoned,
  not observed on a device.
