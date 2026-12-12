import type { Row } from "../../connection/homePairing";

export type HomeSelection = Pick<Row, "macId" | "revision">;

// Navigation preserves the nested object. Restored parameters and links cannot recreate its identity.
let pending: HomeSelection | null = null;

export function beginView(row: Row): HomeSelection {
  pending = Object.freeze({ macId: row.macId, revision: row.revision });
  return pending;
}

export function consumeView(selection: HomeSelection): boolean {
  if (!pending || pending !== selection) return false;
  pending = null;
  return true;
}
