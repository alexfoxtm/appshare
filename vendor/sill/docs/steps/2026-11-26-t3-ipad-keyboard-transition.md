# TB-22 · Keep the shared window steady during iPad keyboard changes

## Diagnosis

TB-21 correctly fits the Mac window to the pane above a docked keyboard. The iPad used that pane for drawing as soon as the keyboard changed. The Mac needed time for the 250 ms viewport debounce, window resize and capture restart. In a 1376 × 944 pt pane with a 464 pt keyboard inset, the old frame briefly drew 700 pt wide. On hide, the short frame moved down 232 pt before a full-height frame replaced it.

The host maps normalized clicks onto its current window frame. A click mapped from an old frame could reach a different point on a Mac window that had already resized.

## Change

The scoped iPad picture spans the full pane. After a docked inset change or a pane resize with the keyboard up, the picture uses the full pane’s fit scale and aligns to the top centre while the Mac refits. The keyboard covers the bottom on show. On hide the region below the short frame is black until the taller frame arrives. A reversal settles immediately if the current frame already has the requested aspect ratio, accounting for encoded pixel rounding.

The first enqueued frame at a different size ends the wait, as does a one-second deadline. The display then fits the whole frame above the keyboard, including a frame from a Mac app whose minimum height exceeds the request. UIKit animates any remaining width and position difference with the keyboard’s timing and respects Reduce Motion. When the frame changes aspect ratio during an animation, its new shape starts at the preceding width and top edge. The display and cursor move in one view. If the capture size stays the same after a timeout, later toggles animate while accepting clicks. A changed capture size lets future toggles wait for a fresh refit.

The viewer drops finger taps and clicks from Pencil, a hardware pointer or the on-screen trackpad when they begin during the wait. A pointer press or drag already sent can continue and release. The viewer still uses TB-21’s docked-keyboard rule, fit dimensions and 250 ms debounce. Focus decisions continue to use the existing scoped keyboard policy. Zoom and pan use the pane above the keyboard, with the scale anchored at that pane’s centre. The input overlay shares the picture’s origin and the visible pane’s height. It inverts the zoom and samples the presented video rect. Editor reveal uses the same coordinates and rechecks the position after the refitted frame arrives. The composition label follows the displayed rect. The iPhone picture is clipped at the visible pane before keyboard padding.

The tap and hold gate applies to the overlay and trackpad click recognizers by identity. Pointer movement and release process all Pencil and indirect-pointer touches in each event. The active press records the touch’s identity so its own end or cancellation releases the held button.

## Evidence

| 1376 × 944 pt with a 464 pt keyboard inset | Before | After |
| --- | ---: | ---: |
| Largest width step on show | 676.34 pt | 0 pt |
| Largest top-edge step on hide | 232 pt | 0 pt |
| Show events with a picture narrower than the settled window | 2 | 0 |

The pure keyboard-transition check passed 936 assertions across 33 timelines and caught all 23 mutants. It checks pan coverage at every visible corner at 2× and 5×, the click gate across repeated unanswered refits, late frames, Mac minimum height, rotations, floating and split keyboards, rapid reversals, and normalized tap mapping. The keyboard-fit check passed 1,059 assertions and caught all 23 mutants, including the repaired pane-relative tap mutant. All 32 existing timeline metrics matched the pre-review results. The added fixed-window timeline records one wait followed by clickable toggles. Animated step sizes are sampled approximations using a 60 Hz, 250 ms illustration.

The stream-zoom, viewport-bounds, pointer-control, phone-keyboard-lift, phone-portrait and full-screen checks passed. The stream-zoom suite caught all 30 mutants after its stroke-ownership pattern was updated to match the current source. The Mac pointer-control mutation suite caught 32 of 33. Its scroll-gesture mutant targets a switch that already included a new case at the starting revision.

The unsigned arm64 iPad Release device build succeeded with Go from `/opt/homebrew/bin` and `CODE_SIGNING_ALLOWED=NO`. The tests used synthetic frames and touches. Physical keyboard animation, decode handoff, and focus behavior still need device acceptance.
