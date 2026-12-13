# `tour`

Run `Tests/checks/tour/run.sh` from the Apple vendor tree. Add `--mutants` to check that the assertions catch individual regressions.

**Checks:** Tour steps and gestures, upgrade preferences, first-picture timing, reconnects, card placement, and copy for each supported layout and setting. The scoped tests cover the admitted frame, share ownership, and the Settings route from the shipping viewer.

**Compiles:** `TourPolicy.swift`, `PhonePortraitLayout.swift`, `DuoPosture.swift`, `TouchHold.swift`, `PhoneKeyRow.swift`, `PhoneKeyboardLift.swift`, `FullScreenPolicy.swift`, `HardwareKeyboardPolicy.swift`, and the shared menu catalog `AppShareSurfaces.swift`.

## Coverage

- Whole-Mac basics has three cards in landscape and four upright. VoiceOver omits the touch card in that mode. Scoped basics always has three cards and keeps Shared Window under VoiceOver. What's New opens on its own from Settings and follows any outstanding basics on an eligible upgrade.
- The existing AppShare defaults keys, migration of unversioned and versioned progress, Skip, stale progress from a second viewer window, and protection for settings written by newer builds.
- The first-picture beat, activity and modal gating, reconnect, Skip, and rotation while a card is visible.
- Keyboard ownership across both Settings handoffs, software keyboard return, and input staying with a file consent decision that interrupted the tour.
- The scoped field's software keyboard is `TourPolicy.scopedFieldKeyboard`. The two focus handlers only gather the screen's gates and the hint, then assign what it returns. The check calls that function. Settings, a tour run, a handoff, a file-consent claim, a composer, and a hint that is gone or `.none` keep the keyboard down.
- Coach-mark placement across phone, tablet, and foldable layouts, including the Larger Picture variant, narrow windows, and accessibility text sizing.
- Every combination of supported feature inputs, the limits on card length, VoiceOver wording, and the four arrow glyphs staying together.

The check uses a disposable defaults suite. SwiftUI rendering, VoiceOver focus, and interactive Settings transitions require a separate UI run.
