# `scoped-scroll`

**Checks:** A one-window share's continuous scroll (`Hello.scopedScroll`, `WindowList.scopedScroll` 1) takes only
finite deltas within one frame, moves a scroll bar in proportion to the points the finger travelled over the area's
scrollable range, with natural direction on both axes, holds sub-half-point moves until they add up, refuses an
extent with nothing to scroll, pages an area without an extent at most once per stroke and axis after a quarter of
the frame, and starts a new stroke after a pause, a moved anchor or a refit.

**Compiles:** `ScopedScroll.swift`.
