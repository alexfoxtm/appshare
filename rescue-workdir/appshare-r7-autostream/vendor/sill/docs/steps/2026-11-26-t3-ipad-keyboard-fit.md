**iPad: the shared window fills the space above the keyboard, whole (2026-11-26, branch `t3/ipad-keyboard-fit` from main at 2dbd882; TB-21).**

What the owner saw: iPad Pro 13" sideways (1024×768 pt as reported), a Claude window shared, the full-width
software keyboard up (about the bottom 45 %): the window drawn as a small box about half the width, at the
top centre, black bands both sides.

## Diagnosis

The scoped viewer (`StreamScreen.scopedViewer`) does two things with the keyboard, and they disagreed.

- It measures the keyboard's overlap with the pane (`scopedKeyboardInset`) and pads the picture up by it
  (`.padding(.bottom, kbInset)`): the stream view, and the display layer and input view inside it, are the
  pane above the keyboard. That part was right.
- It sends the Mac the area to fit the window to (`scopedFitSize`, the viewport with `fitSharedWindow`).
  Since 7a997e2 that area was the pane above the keyboard only while iTerm2 took keys
  (`terminalFitHeight`); for every other keyboard (a Claude field's, `scopedFieldKeyboard`; an inline
  field's) it stayed the whole pane, about 1024×716.

So the Mac window kept the whole pane's shape and AVSampleBufferDisplayLayer's `resizeAspect` fitted it,
correctly, into the ~370 pt left above the keyboard: 1024×716 into 1024×370 is about 530×370, centred: the
half-width box. Not a second scale: StreamZoom is identity at 1×, and HEVCDisplayView (drawing, the pointer
sprite) and InputOverlay (touches) already used one `videoRect` over one set of bounds. The wrong rect was
the one the Mac was fitted to (the full pane, not the area above the keyboard). Also, the person's own
keyboard (the Compose button, a hardware keyboard's bar) was not counted at all outside iTerm2, so it
covered the window's bottom.

## The fix

`iOSClient/StreamFit.swift` (pure, CoreGraphics only) holds the rules, and everything takes them from it:

- `keyboardInset(pane:keyboard:streamKeyboard:terminalBar:)`: a keyboard takes its overlap from the pane
  only when it is docked (`isDocked`: as wide as the pane within a point, reaching its bottom) and it is
  the stream's (a field's, the person's, a hardware keyboard's hold; not while Settings, the pairing
  overlay, the tour, a composer sheet or the window picker is open). A floating keyboard is narrower and a
  split or undocked one stops short of the bottom: neither takes height. A hardware keyboard's docked
  shortcut bar does. The terminal key bar adds 46 pt, as before. Never the whole pane.
- `fitSize(pane:inset:)`: the area the Mac window is fitted to is the pane left above the keyboard, in
  whole points (no shorter than 200 pt, or the pane if shorter: the old terminal floor, now for all). The
  Mac window takes that shape and its picture fills the pane edge to edge, whole. When the keyboard goes,
  the inset is 0 and the whole pane goes back.
- `videoRect`, `fraction`, `point`: the `resizeAspect` rect, a touch's fraction of the frame, and the
  sprite's inverse. `HEVCDisplayView.videoRect` and `placeCursor` and `InputOverlay.normalized` call them,
  so drawing and mapping share one source (the zoom comes off first, StreamZoom.unzoomedPoint).

Animation: KeyboardFrameMonitor publishes the keyboard's frame inside the keyboard's own animation
(`withAnimation(.easeOut(duration:))`), so the pad animates with it; the fit change then waits 0.25 s (the
existing debounce) before the viewport goes, and the Mac's re-fitted frames replace the interim picture
(the old shape drawn whole in the smaller pane for that moment). Rotation, a keyboard's height change, a
floating/docking switch and the hardware bar each re-measure the same way.

Unchanged: the wire (the viewport and `fitSharedWindow` as they were), the Mac host, the desktop (non-scoped)
layouts, Galaxy (`vendor/sill-android` untouched). The kept branch `t3/scoped-window-min-width-fit` is host
only and already expects shorter areas from the keyboard (its floor reads the width; a terminal session
skips it); nothing here conflicts with it.

## Verified

- `Tests/checks/keyboard-fit` (new): 1059 cases, 23 of 23 mutants caught. iPad 13" and 11" sideways and
  upright; no keyboard, docked 45 %, hardware bars 55 and 70 pt, mid 30 %, floating, split/raised,
  undocked, zero height; a Mac window that takes the size and wide, tall and square ones; mapping of the
  centre, corners, edges, a known point, the bars and the sprite after each re-fit, a sequence and a turn;
  the zoom.
- Related checks pass: stream-zoom, viewport-bounds, pointer-control, full-screen, phone-keyboard-lift,
  phone-portrait, design-tokens, repo-rules; `Tests/checks/run-all.sh`: 113 of 113 pass.
- The unsigned iPad device build (`network/build.sh apple`, then xcodebuild Release `generic/platform=iOS`
  with `CODE_SIGNING_ALLOWED=NO`, Go 1.27.4 from /opt/homebrew/bin) succeeds. No Mac or shared Swift
  module changed, so no macOS build was needed.

Untested for Noah: on the iPad itself. A Mac app whose minimum height is more than the pane above the
keyboard (about 370 pt sideways on the 11") cannot take that shape; it comes taller and is drawn whole and
smaller (larger than before, still not edge to edge). Each keyboard show and hide resizes the Mac window,
as iTerm2's has since 7a997e2.
