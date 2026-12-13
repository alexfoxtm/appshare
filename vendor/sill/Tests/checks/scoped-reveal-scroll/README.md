# `scoped-reveal-scroll`

**Checks:** Continuous scroll's last resort for a web view with no scroll bar and no page action (Chromium,
Electron: `ScopedRevealScroller`) takes as content out of view only a scroller-clipped sliver (height 0 or 1, wider
than one point) on the finger's side or a true frame wholly past the visible edge and no taller than the view, never
visually hidden 1×1 text or a frame across the view; picks the leaf nearest the view in document order from the
anchor (or the region's nearest when the anchor is a container), skipping dead ones; measures with a visible leaf of
the same stretch by the edge the scroller cannot clip; owes a reveal only after `threshold` of travel, one at a
time, measured before the next and not sooner than `interval`; sets a measured move against the finger's travel and
carries an overshoot as credit; restarts on a reversal; and ends a direction after two reveals that moved nothing.

**Compiles:** `ScopedRevealScroll.swift`.
