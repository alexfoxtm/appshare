import type { HomeFilesEvent } from "./sendFilesContract";

/**
 * One press on a saved Mac's "Send files…": the run's owner token plus the
 * pairing revision it began on. The owner is a number because the contract and
 * Android's `Int` are numbers, unlike Mirror's string token.
 */
export type SendSelection = Readonly<{
  macId: string;
  revision: string;
  owner: number;
  /** The Mac's name at press time, so the route can speak it before any event. */
  name: string;
  /** Android: the staged drop this run adopts and sends once its list is open. */
  dropToken?: string;
}>;

// A process restart resets this, but native state does not survive one either.
// The time seed keeps a JS reload from reusing an owner native still holds.
let nextOwner = Math.floor(Date.now() / 1000) % 0x7ffffffe;
let pending: SendSelection | null = null;

/** Allocates this run's owner and binds it to one press. */
export function beginSend(
  row: {
    readonly macId: string;
    readonly revision: string;
    readonly name: string;
    readonly dropToken?: string;
  },
  owner?: number,
): SendSelection {
  // A drop is already copied under a native owner before the screen exists:
  // the screen adopts that exact run instead of minting a second one.
  if (owner === undefined) nextOwner = nextOwner >= 0x7ffffffe ? 1 : nextOwner + 1;
  const selection: SendSelection = Object.freeze({
    macId: row.macId,
    revision: row.revision,
    owner: owner ?? nextOwner,
    name: row.name,
    ...(row.dropToken === undefined ? {} : { dropToken: row.dropToken }),
  });
  pending = selection;
  return selection;
}

/** A retained or restored route must never reissue a press. */
export function consumeSend(selection: SendSelection | null | undefined): boolean {
  if (!selection || pending !== selection) return false;
  pending = null;
  return true;
}

/**
 * The one gate for native snapshots: an event belongs to this run only while
 * it is open and carries this run's owner. Anything else is stale and dropped.
 */
export function acceptHomeFiles(
  owner: number,
  open: boolean,
  event: HomeFilesEvent,
): HomeFilesEvent | null {
  return open && event.owner === owner ? event : null;
}
