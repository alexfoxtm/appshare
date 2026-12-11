import type { VerticalHinge } from "../lib/layout";

export type HingeOrientation = "horizontal" | "vertical";

/**
 * A fold's crease in this view's dp coordinates. `orientation` is the fold axis:
 * `vertical` is book posture (a side-by-side crease) and `horizontal` is
 * tabletop or laptop posture (a crease across the screen).
 */
export interface Hinge extends VerticalHinge {
  readonly orientation: HingeOrientation;
  readonly y: number;
  readonly height: number;
}

export function AndroidHingeObserver(_props: {
  readonly onChange: (hinge: Hinge | null, windowHinge: Hinge | null) => void;
}) {
  return null;
}
