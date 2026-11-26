# TB-22 · Keep the shared window steady during iPad keyboard changes

## Diagnosis

TB-21 correctly fits the Mac window to the pane above a docked keyboard. The iPad used that pane for drawing as soon as the keyboard changed. The Mac needed time for the 250 ms viewport debounce, window resize and capture restart. In a 1376 × 944 pt pane with a 464 pt keyboard inset, the old frame briefly drew 700 pt wide. On hide, the short frame moved down 232 pt before a full-height frame replaced it.

The host maps normalized clicks onto its current window frame. A click mapped from an old frame could reach a different point on a Mac window that had already resized.

## Change

The scoped iPad picture and input view span the full pane. After a docked inset change or a pane resize with the keyboard up, the picture uses the full pane’s fit scale and aligns to the top centre while the Mac refits. The keyboard covers the bottom on show. On hide the region below the short frame is black until the taller frame arrives. A reversal settles immediately if the current frame already has the requested aspect ratio, accounting for encoded pixel rounding.

The first enqueued frame at a different size ends the wait, as does a one-second deadline. The display then fits the whole frame above the keyboard, including a frame from a Mac app whose minimum height exceeds the request. UIKit animates any remaining width and position difference with the keyboard’s timing and respects Reduce Motion. When the frame changes aspect ratio during an animation, its new shape starts at the preceding width and top edge. The display and cursor move in one view. The input overlay inverts the zoom and samples the presented video rect for each point.

The viewer drops finger taps and clicks from Pencil, a hardware pointer or the on-screen trackpad when they begin during the wait. A pointer press or drag already sent can continue and release. The viewer still uses TB-21’s docked-keyboard rule, fit dimensions and 250 ms debounce. Focus decisions continue to use the existing scoped keyboard policy. At zoom, editor reveal uses the transition geometry and rechecks the position after the refitted frame arrives.

## Evidence

| 1376 × 944 pt with a 464 pt keyboard inset | Before | After |
| --- | ---: | ---: |
| Largest width step on show | 676.34 pt | 0 pt |
| Largest top-edge step on hide | 232 pt | 0 pt |
| Show events with a picture narrower than the settled window | 2 | 0 |

The pure keyboard-transition check passed 866 assertions across 32 timelines and caught all 21 mutants. It includes a timeout and late frame, Mac minimum height, rotations, floating and split keyboards, rapid reversals, and normalized tap checks at 1× and 2×. The timeline log records each rect. Animated step sizes are sampled approximations using a 60 Hz, 250 ms illustration.

The unsigned arm64 iPad Release device build succeeded with Go from `/opt/homebrew/bin` and `CODE_SIGNING_ALLOWED=NO`. The tests used synthetic frames and touches. Physical keyboard animation, decode handoff, and focus behavior still need device acceptance.
