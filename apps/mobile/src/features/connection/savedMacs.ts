import type { Row } from "../../connection/homePairing";

/** A saved-Mac press: open the Mirror stage, or start one target directly. */
export type ViewIntent = "screen" | "window";

export type HomeSelection = Pick<Row, "macId" | "revision"> & {
  readonly intent?: ViewIntent;
  /** Distinguishes two presses on the same Mac and revision. */
  readonly press?: number;
};

/** The fields that identify one saved-Mac pairing revision. */
export type FavoriteRow = Pick<Row, "macId" | "source">;

export type SavedMacsTab = "favorites" | "devices" | "windows";
export type SavedMacsLayout = "grid" | "list";

/** The saved-Macs surface's ink for one appearance. */
export type SavedMacsPalette = {
  readonly background: string;
  readonly foreground: string;
  readonly muted: string;
  readonly hairline: string;
};

const HASH_VERSION = "device-favorite-v1";
function hashFavorite(seed: string): string {
  let h1 = 1779033703;
  let h2 = 3144134277;
  let h3 = 1013904242;
  let h4 = 2773480762;
  for (let index = 0; index < seed.length; index++) {
    const code = seed.charCodeAt(index);
    h1 = h2 ^ Math.imul(h1 ^ code, 597399067);
    h2 = h3 ^ Math.imul(h2 ^ code, 2869860233);
    h3 = h4 ^ Math.imul(h3 ^ code, 951274213);
    h4 = h1 ^ Math.imul(h4 ^ code, 2716044179);
  }
  h1 = Math.imul(h3 ^ (h1 >>> 18), 597399067);
  h2 = Math.imul(h4 ^ (h2 >>> 22), 2869860233);
  h3 = Math.imul(h1 ^ (h3 >>> 17), 951274213);
  h4 = Math.imul(h2 ^ (h4 >>> 19), 2716044179);
  h1 ^= h2 ^ h3 ^ h4;
  h2 ^= h1;
  h3 ^= h1;
  h4 ^= h1;
  return [h1, h2, h3, h4].map((value) => (value >>> 0).toString(16).padStart(8, "0")).join("");
}

// A native revision changes when the process restarts. A favorite is a display
// preference only. Viewing and Forget still require the current row and revision.
export function deviceFavoriteKey(row: FavoriteRow): string {
  return hashFavorite(`${HASH_VERSION}\u0000${row.source}\u0000${row.macId}`);
}

// Local presentation filters only. A nearby discovery name is never an input:
// unauthenticated Bonjour labels cannot hide or merge a saved peer.
export function filterSavedMacRows(
  rows: readonly Row[],
  options: {
    readonly query: string;
    readonly tab: SavedMacsTab;
    readonly favorites: ReadonlySet<string>;
  },
): readonly Row[] {
  const query = options.query.trim().toLocaleLowerCase();
  return rows.filter((row) => {
    if (query && !row.name.toLocaleLowerCase().includes(query)) return false;
    if (options.tab === "favorites" && !options.favorites.has(deviceFavoriteKey(row))) return false;
    return true;
  });
}

/** One saved row may say Online now only when its own peer ID is in the live
 * set, never a name. No peer, a non-saved row or a cleared set shows nothing. */
export function isOnlineNow(
  row: Pick<Row, "peer" | "state">,
  online: ReadonlySet<string> | null,
): boolean {
  return row.state === "saved" && row.peer !== undefined && online !== null && online.has(row.peer);
}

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
