**Windowed iPad session pill fits narrow windows (2026-12-18, branch `issue-141-session-pill` from main at 18790234).**

Issue #141. On a windowed iPad the scoped header reserved the 64 pt system window-button inset on both sides and
the session pill kept its regular fixed width, so a 320 pt Slide Over and a one-third Split View pushed Disconnect
and the collapse handle past the trailing edge.

## What changed

- `iOSClient/ScopedHeaderLayout.swift` holds the header's horizontal layout: the leading inset stays 64 pt over
  window buttons (12 pt otherwise) while the trailing inset is always 12 pt, and the pill switches to compact
  metrics when the regular row does not fit the content width. The compact stream pill is 238 pt wide before any
  title, which fits the 244 pt content area of a 320 pt Slide Over. Wide windows keep the 64 pt leading inset and
  the regular 42 pt buttons; full screen keeps 12 pt on both edges.
- `ScopedWindowHeader` pads leading and trailing insets separately and reads its spacing, button sizes, title
  limits and picker title limit from `ScopedHeaderLayout`. `StreamScreen.scopedHeaderLeadingInset` keeps the same
  iPadOS 26 windowed condition through the layout's two constants.
- `PillSessionMenuButton` takes the pill's button side so the session menu matches the compact row.
- `Tests/checks/scoped-header-pill` checks the narrow widths (320, 341.3, 344 and 360 pt), wide and full-screen
  cases, and the source wiring. No landscape VoiceOver region, MirrorDock, desktop switching, Galaxy client, Mac
  host, pairing or wire-format code changed.

## Verified

- `Tests/checks/scoped-header-pill/run.sh`: 96 passed, 0 failed.
- `Tests/checks/repo-rules/run.sh`: passed.

## Untested

- On-device iPad Slide Over and one-third Split View layout. No iPad or simulator was touched and no Xcode app
  build was started here.
