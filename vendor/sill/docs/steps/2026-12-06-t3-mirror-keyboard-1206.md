**App Windows taps on native rows and stock controls, safely (2026-12-06, branch `t3/mirror-keyboard-1206` from main at e88e6aa).**

## Native rows (Mail-style lists)

A tap on a native table or outline row that nothing on its hit path takes as a press selects that row through
Accessibility (b9d2f4d7). It is now held to what the tap itself saw:

- Only plain row content (text, an image, a cell, a plain group) whose action lists, and the row's, were read and
  lack a press selects the row. A control in the row, an unknown element, or an action list that could not be read
  (a busy app's timeout, a gone element) selects nothing (`ScopedPopupClick.actionLookup`, `nativeRowSelection`).
- The container's selection is read first: exactly the row is the click's whole effect, an unreadable one is not
  written. Only an exact read-back accepts the tap; another selection refuses it; no read-back is neither.
- Immediately before the write, or before accepting a row already selected, `rowRefusal` refreshes the grant,
  trust, secure input, the launch, focus (unless this tap just focused the window), the point inside the live frame
  and uncovered, and the system's and the app's element at the point. The fresh path must reach the shared window
  and, read again as the tap's routing reads it (roles, action lists, a pointer role taking the press), resolve to
  the same row in the same table or outline (`rowStillHit`): an embedded button that appeared over the row's text
  meanwhile refuses.
- Where a tap goes on its path is one function (`ScopedPopupClick.route`): the nearest element listing the action,
  or for a press the nearest pointer role; a row only when nothing takes it. `Tests/checks/scoped-popup` checks it
  directly instead of matching source text.

Verified with the disposable AppKit fixture replays in `~/orca/tmp/appshare-mail-window-tap-294` (no real Mail, no
pointer delivered): the full run and its Accessibility-only variant hold 30 of 30 expectations, and the changed-child
case (a button inserted over row 1 while the selection is read) now refuses and keeps row 2.

## Combo box arrows and custom search fields

- A tap on an editable combo box's arrow (or a search field's own button), the enabled `AXButton` directly inside
  the editor on the hit path whose action list lists the press, presses that button through the usual press path
  instead of focusing the editor, so the list opens (`ScopedPopupClick.editorButtonTakesPress`). A tap on the combo's
  text still edits it; a disabled or unreadable button, or a button inside a plain text field, leaves the editor.
- A field that reports the `AXSearchField` role itself is an editor everywhere (`ScopedPopupClick.editorRole`), as
  the focused keyboard already treated it; a tap at its frame now selects it. Secure and other-window fields refuse
  as before.

Verified with the disposable AppKit fixture (`~/orca/tmp/appshare-mail-window-tap-294/b-native`, pointer clicks
intercepted): the arrow opened the stock `NSComboBox` list once, the combo's text chose the editor, the custom
`AXSearchField` was chosen, and the search, secure, row and stock-control cases kept their results.

## Tap limit and a missing adapter

- The 80 ms tap limit and the wheel's 0.36 s limit are charged only by a point the host can use
  (`ScopedPopupClick.admit`): a tap parked on the picture's trailing edge (1.0) or a non-finite point is refused
  before it is charged, so the next interior tap is not dropped. Usable taps keep their spacing.
- A point at 0 is usable (some destinations act on the leading pixel), but it maps onto the window's leading
  edge, which the strict row and pointer gates refuse as outside. Such a refusal gives the tap's charge back
  (`ScopedPopupClick.refund`, the adapter's `onOutside`), only while no later tap has been charged, so a left or
  top edge release no longer drops an interior tap 50 ms later and usable taps keep their 80 ms spacing.
- A controlled ordinary share that started before its window could be identified exactly had no adapter, and every
  tap refused until the window was picked again. A refused tap (discarded) now starts one bounded retry of the start's
  own proof: the exact window, owner process and launch at the share's bound frame, two equal samples 80 ms apart,
  each while the same grant, recipient control and live frame hold (`ScopedPopupClick.stableMatch`,
  `recoverScopedAdapter`). Only then are the adapter and its callbacks installed (`installScopedAdapter`, the start's
  own code); a later tap uses it. A window that now needs panel routing is left as it is.
- Full Screen Mirror tap echo. A viewer whose hello carries `mirrorFieldTap` 1 (with `mirrorFieldFocus` 1) gets
  `viewerModes.mirror.fieldTap` 1 with its control scope. It then tags each admitted release with a fresh lowercase-UUID
  token, the App Windows tag (`fieldTap`, `fieldTapScope` = the Mirror control scope, `ScopedFieldTap.taggedMirrorRelease`),
  and the host echoes that token as `fieldTap` in the kind 207 `text` hint that this release finds in an editor
  (`ScopedFocusSampler.tapToken`). `none`, `secure` and untagged releases carry none. A tag that does not verify for the
  connection's control scope still releases the button but gets no hint. The token lives with the observer's pending tap,
  so a later tap, the tap's 0.75 s deadline and the observer's retirement end it. Without the advertisement a viewer keeps
  its conservative policy (Galaxy: down after a person's dismissal until the next admitted picture tap).

## Untested

Real Mail rows, the installed host, devices and live focus or Secure Event Input transitions. The adapter recovery
was checked through its decision function and a host build; no live share started without a match.
