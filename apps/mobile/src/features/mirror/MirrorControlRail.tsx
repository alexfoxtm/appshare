/**
 * The one docked-controls rail: the capsule items in order, as a right-hand
 * column on a vertical crease (Duo) or a horizontal row on the native edge
 * (iPad top, Galaxy bottom). Orientation is a prop: no per-device copies.
 */

import { MirrorControlCapsule, type MirrorControlCapsuleProps } from "./MirrorControlCapsule";

export type MirrorControlRailOrientation = "vertical" | "horizontal";

export type MirrorControlRailProps = MirrorControlCapsuleProps & {
  readonly orientation: MirrorControlRailOrientation;
};

export function MirrorControlRail({ orientation, ...capsule }: MirrorControlRailProps) {
  return <MirrorControlCapsule {...capsule} column={orientation === "vertical"} />;
}
