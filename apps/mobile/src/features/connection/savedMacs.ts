import type { Row } from "../../connection/homePairing";

/** A saved-Mac press: open the Mirror stage, or start one target directly. */
export type ViewIntent = "screen" | "window";

export type HomeSelection = Pick<Row, "macId" | "revision"> & {
  readonly intent?: ViewIntent;
  /** Distinguishes two presses on the same Mac and revision. */
  readonly press?: number;
};

// Navigation preserves the nested object. Restored parameters and links cannot recreate its identity.
let pending: HomeSelection | null = null;
let presses = 0;

export function beginView(row: Row, intent?: ViewIntent): HomeSelection {
  pending = Object.freeze({
    macId: row.macId,
    revision: row.revision,
    ...(intent === undefined ? {} : { intent }),
    press: ++presses,
  });
  return pending;
}

export function consumeView(selection: HomeSelection): boolean {
  if (!pending || pending !== selection) return false;
  pending = null;
  return true;
}
