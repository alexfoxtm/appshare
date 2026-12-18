**Two same-titled windows keep their own picture and their own tap (2026-12-17, branch `issue-112-picker-same-title` from main at afa3fa5).**

Issue #112: in the Windows card grid, two windows of one app with one title
(two Terminal windows, two Finder windows on Downloads) shared a thumbnail, and
a retry could open the other one.

## What changed

- `picture(for:)` asks `client.pickerPreviews[item.id]` first. The choice id is
  exact; the app-name-and-title lookup is only a fallback now.
- `sessionImage(_:)` returns a live thumbnail only when exactly one window
  matches the app and title. Two matches are ambiguous, so neither card borrows
  the other's picture.
- `captureImages()` keeps the stable `imageKey` cache only for keys that name a
  single choice (`PickerCardBoard.uniqueImageKeys`). A key shared by a
  same-titled pair is dropped instead of letting the last window overwrite the
  first.
- A retry remembers the tapped card's rank among the choices that share its
  picture key (`PickerCardBoard.retryIndex`, `equalRank`). After the reload it
  reopens that rank while the key is still there, then falls back to the first
  match. Choice ids are per offer, so rank is the identity that survives.

## Verified

- `Tests/checks/picker-cards` passed, including new checks: two same-titled
  windows share one picture key, a shared key is never a stable picture, and a
  retry at rank 1 reopens the second window (with the nil and out-of-range rank
  fallbacks).
- `swiftc -parse` on `PickerCardGrid.swift` and `PickerCardModel.swift`.

## Untested

Rendered iPad layout and a live retry against a Mac. No device build was run:
two Xcode builds were already running on this Mac.
