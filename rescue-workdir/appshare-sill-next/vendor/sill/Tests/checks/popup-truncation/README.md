# `popup-truncation`

**Checks:** the Settings pop-up adapter's middle truncation
(`Sources/SillMenuBar/AppSharePopUp.swift`, look-parity row 16): a title that
fits the closed button comes back unchanged, including the exact-fit boundary;
a title that does not is shortened in the middle, never at the end, so an app's
name and a window's end stay visible. The shortened title carries one "…" and
fits the width, keeps a non-empty head and tail of the original, never grows
when the width shrinks, and a one-character or empty title is left alone.

**Compiles:** `final class AppShareNativePopUpButton` verbatim from
`Sources/SillMenuBar/AppSharePopUp.swift` (AppKit only: the surrounding
SwiftUI adapter and its `ControlSize` bridge are not needed for the truncation
and are not compiled here), with this check's `main.swift`. No pop-up is made
and nothing is drawn; only `displayTitle(_:font:width:)` runs, against the
system font's real metrics.

- `Tests/checks/popup-truncation/run.sh` compile and run the check
- `Tests/checks/popup-truncation/run.sh --mutants` one-line mutants of the
  truncation; each must fail it
