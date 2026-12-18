**Full Screen Mirror's Fill covers the whole glass on iPad (2026-12-17, branch `issue-81-ipad-fill` from main at 3596304).**

Issue #81. On a 13-inch iPad Pro in landscape, Full Screen Mirror with Fill on and the top strip showing left a
black band under the macOS Dock. Only the panel background ignored the safe area (`mirrorBackgroundEdges`). The
picture's `GeometryReader`, and so `ZoomedStreamView`'s pane, stopped at the bottom home-indicator inset, Fill
covered that smaller pane (`StreamZoom.coverScale`), and the inset showed as the band.

## What changed

- `mirrorPictureEdges` (`iOSClient/ContentView.swift`): in Fill beside the top strip, `.bottom` and `.horizontal`;
  no edge otherwise, Fit included, and none beside the vertical bar, whose controls the picture must not cover.
- The live picture's `GeometryReader` takes `.ignoresSafeArea(.container, edges: mirrorPictureEdges)`. The page,
  the pane the zoom measures, and the `InputOverlay` in the same ZStack share the whole area from the strip to the
  bottom glass. Fill then crops only the sides, so the Mac's menu bar stays fully visible under the strip. The
  pinch's Fill floor to 5× and back, and a tap landing on the pixel under the finger, are unchanged, since the pane
  and the overlay's frame are the same. `.container` keeps the keyboard's inset.
- Only `mirrorPicture` and the new edge set changed. The Duo rail (`mirrorScreenStack`, `mirrorRailItems`,
  `mirrorRailButton`, PR #83), `BesideSafeArea`, the mode bar, pairing, capture, the wire format, signing and
  desktop switching are untouched, and `design/tokens.json` is unchanged.

## Verified

- `Tests/checks/run-all.sh stream-zoom mirror-dock keyboard-fit`: all passed (132, 172 and 1115 checks).
- `./scripts/build-ipad.sh simulator`: built AppShare 0.6.2 (380) for the simulator, unsigned.

## Untested

- The visible result on hardware. No 13-inch iPad Pro run was made here (no UDID, no signed install); the
  coordinator drives the device. The check above is the pane's math and the build, not a screenshot.
