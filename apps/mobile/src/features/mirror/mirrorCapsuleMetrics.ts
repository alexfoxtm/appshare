/**
 * The metrics the stage still reads from the retired control capsule.
 *
 * The capsule UI is gone (the Neon rail draws the controls), but the stage
 * keeps these numbers for the popover anchor, the deck plan and the chrome
 * idle wait.
 */

/** Nominal control row height: the popover anchor and the deck plan. */
export const MIRROR_CAPSULE_HEIGHT = 56;
/** Docked top padding inside the deck; the popover accounts the same pad. */
export const MIRROR_DOCKED_TOP_PAD = 12;

/** Duration the floating chrome waits before collapsing to a handle. */
export const MIRROR_CAPSULE_IDLE_MS = 4000;
