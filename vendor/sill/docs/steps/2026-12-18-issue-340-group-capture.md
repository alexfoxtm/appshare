**Share One Window: the window and its panels together (2026-12-18, branch
`issue-340-group-capture` from `origin/mac/0.7.0`, issue #340, part of #337).** A shared window was
one window to the capture, so a menu or a sheet opened from it never reached the phone, and a tap
landed behind it. This is the Mac host's half, clean-room Swift from the accepted design; the
device's parsing and display are another lane.

- `WindowGroup` (pure, `Tests/checks/window-group`): the shared window plus a sheet whose AX parent
  is it, same-process pop-up UI at the pop-up menu level (tightened to its AX frame inside the CG
  shadow, or joined by AX ancestry when it crosses the window), and a modal that became key
  directly from it, latched until it closes or focus returns. Other documents, inspectors, system
  dialogs, the Dock, the menu bar and AppShare's own windows never join. The canvas is the union
  clamped to W's display and rounded to 16 points, with a one-second hold after the last companion.
  Rule 4 (the Open and Save Panel Service) is written and tested as a vector but not enabled at
  runtime: its listing and AX tie are issue #340's open question, unproven on this Mac.
- `WindowGroupResolver`, `WindowGroupObserver`, `WindowGroupSession`: the CG rows and AX tree,
  the six AX notifications, and the switch between `desktopIndependentWindow` and
  `SCContentFilter(display:including:)` with `includeMenuBar` off. The coordinator applies it in
  place and only re-applies a changed mapping.
- `CaptureGeometry` (kind 224, `Hello.captureGeometry`/`WindowList.captureGeometry`) and
  `CaptureGeometryPolicy` (`Tests/checks/capture-geometry`): the generation, the canvas, W inside
  it, companions and pixel size; buffers of the old picture are dropped until the new one proves
  itself; a stamped press or scroll from an older generation is dropped and a release always goes.
- `WindowCapture.applyGroup` updates the filter and the crop/size on the running stream.
  `swift build --target SillHostCore` compiles. Not run on a device: no Mac app was built or
  installed, and the iPad and the Duo were left to the lane photographing them.
