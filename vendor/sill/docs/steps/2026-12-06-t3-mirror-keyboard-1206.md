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

## Native slider (kind 219)

- Negotiation. A device says `scopedSlider` 1 in its hello with `scopedFieldTap` 1. The host lists `scopedSlider` 1
  beside `fieldTapScope` only to the share's controlling recipient with the exact-window adapter (not the panel
  pointer). Older peers never see the key and keep the click.
- Open. A verified tagged left release (`fieldTap` for this `fieldTapScope`) that hits an enabled `AXSlider` with a
  settable `AXValue` in the exact window, directly or through its `AXValueIndicator`, gets
  `{"op":"open","scope","target","tap","value","min","max","allowed"?,"label"?}` instead of a click. The open presses,
  clicks and writes nothing. `target` is a fresh lowercase UUID for this open, and `tap` echoes the release. The values
  are finite, `min < max`, and the value lies inside. `allowed` is the slider's `AXAllowedValues` (2…64, strictly
  increasing, inside the bounds), absent when the slider is continuous. `label` is its `AXTitle` or `AXDescription`
  (at most 80 characters), when it has one. A slider whose numbers do not fit gets the earlier click.
- Set. The device previews locally and sends `{"op":"set","scope","target","edit","value"}` once per release with a
  fresh `edit`. Kind 219 passes picture input's gates first. While the share refits or is paused in the background,
  or without capture permission, its exact bounds or control, the target is retired; pause, refit, capture restart and
  stop retire it as well. The host answers each `edit` once, and ignores its repeats, even after other edits. It
  refuses, without writing or retrying, when any of these holds:
  - another or a retired target is named;
  - the action is no longer allowed;
  - the slider is gone, disabled, not settable, outside the exact window, or its `AXIdentifier` changed (an element the
    app reused for another control);
  - its bounds or allowed values changed;
  - the value is outside them, or not exactly one of the allowed values. Listed values are compared exactly, so `0` and
    `1e-8` stay apart on a 0…100 range; only a continuous slider has a tolerance.
  Each set of numbers counts only if the control was still the one offered (same identity, enabled, settable, and,
  read last, on a path through the exact window) both before and after reading them. A value equal to the Mac's
  answers `unchanged`. Otherwise the host runs that same check right before the setter, then the grant check, writes
  `AXValue` once, and answers
  `{"op":"result","scope","target","edit","status":"set|unchanged|refused","value"?}`:
  - Accessibility refused the write: `refused`.
  - It succeeded: `set` with the Mac's value read back, which can differ when the app coerces it. If that value
    cannot be read from the same control in the same window and on the same scale, `set` comes without a value and the
    target is retired; the device shows no value as confirmed.
  Both retire the target. Accessibility has no transaction across processes: every read and the write are separate
  calls into the app. These checks narrow the time in which a change can slip in; they do not lock the control.
- Galaxy shows a compact panel at the bottom of the picture with a platform SeekBar. It has the slider's label only when
  the Mac sent one, the value, and no buttons. A drag previews locally, and letting go sends one `set`. Each TalkBack or
  keyboard step is a release.
  - A touch the system cancels sends nothing and puts the thumb back.
  - A touch that ends where it began sends nothing, so the Mac's own number is not replaced by a nearby position.
  - A release sends unless its value is the one last asked for. That is the pending request's while one is out, so
    going back to the Mac's value before the first result still reaches the Mac; otherwise it is the Mac's.
  - Values show, on screen and to TalkBack, with enough places to tell every selectable value apart (25.4 on 0…100,
    0.002 next to 0).
  Only the open answering the latest tagged release for the current scope shows it. Only the result for the latest edit
  moves it, so an older readback never overwrites a newer adjustment. A refusal, a `set` without the Mac's value, a
  picture tap, Back, or a change of share, scope, window, lock or session closes it without a write. A `set` that cannot
  be sent closes it as well.

## Untested

Real Mail rows, the installed host, devices and live focus or Secure Event Input transitions. The kind 219 replay
through the real Accessibility adapter against AppKit sliders (continuous, right-to-left, tick-snapped, unevenly listed,
coerced, disabled, replaced and rescaled) is built but did not run: with the console locked, Accessibility exposes no
windows for the fixture. The adapter recovery
was checked through its decision function and a host build; no live share started without a match.
