# `keyboard-fit`

**Checks:** the scoped viewer's fit above the iPad's software keyboard (TB-21): a docked keyboard, a full-height one (45 %), a hardware keyboard's shortcut bar (55 and 70 pt) or a mid-height one, takes its overlap from the pane, and the Mac window is fitted to the pane left above it (no shorter than 200 pt, or the pane), so a window that takes the size asked fills that pane edge to edge, whole (the owner's 1024×768 case: the full width, not the old half-width box); a floating, split, undocked or zero-height keyboard, or one that is not the stream's, takes nothing; the terminal key bar adds 46 pt; the picture of any Mac window (one that takes the size, wide, tall, square) is whole, as large as fits and centred; a touch maps through the zoom and the drawn rect onto the Mac window (centre, corners, edges, a known point; the bars no click, a drag clamped; the pointer sprite's inverse), on iPad 13" and 11" sideways and upright, for each keyboard and with none (hiding the keyboard returns the whole pane), and after a turn with the keyboard up; at 1× the zoom adds no second scale

**Compiles:** `iOSClient/StreamFit.swift`, `iOSClient/StreamZoom.swift` (module.txt, through `module.py`)

`run.sh --mutants` changes StreamFit.swift in one place per mutant (the old full-pane fit, the docked test's
width and bottom, whose keyboard, the terminal bar, the floor, aspect fill, centring, a second scale, the
mapping's bars, clamp and rect, the sprite); each must make the check fail.
