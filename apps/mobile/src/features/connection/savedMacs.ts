import type { Row } from "../../connection/homePairing";

/** A saved-Mac press: open the Mirror stage, or start one target directly. */
export type ViewIntent = "screen" | "window";

export type HomeSelection = Pick<Row, "macId" | "revision"> & {
  /** The saved Mac's display name at press time; the Mirror stage labels the connection with it. */
  readonly macName?: string;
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

/** The grid's gutter, shared with the rendered rows. */
export const SAVED_MACS_GRID_GAP = 20;
/**
 * A card narrower than this is not worth a column: its caption and actions
 * crowd. It is small enough that two cards still fit the split's list pane on
 * the Duo inner display and on a 1024-class iPad.
 */
export const SAVED_MACS_GRID_MIN_CARD_WIDTH = 180;
/**
 * Regular width, where the list and the selected Mac's detail share the screen.
 * Width against height only, never the idiom: a phone in landscape is still
 * too short for two readable panes, while the Duo inner display and an iPad
 * in either orientation are not.
 */
export const SAVED_MACS_SPLIT_MIN_WIDTH = 700;
export const SAVED_MACS_SPLIT_MIN_HEIGHT = 500;
/**
 * A window this narrow is a phone (or a compact window): its grid keeps one
 * column, so a card is never squeezed beside another just because the window
 * itself would fit two.
 */
export const SAVED_MACS_COMPACT_MAX_WIDTH = 600;

export function isSavedMacsSplitWidth(input: {
  readonly width: number;
  readonly height: number;
}): boolean {
  return input.width >= SAVED_MACS_SPLIT_MIN_WIDTH && input.height >= SAVED_MACS_SPLIT_MIN_HEIGHT;
}

/**
 * Cards per row: an adaptive even count, never more than the cards can fill,
 * one for a lone card, and `maxColumns` caps a compact window at one column.
 */
export function savedMacsGridColumns(input: {
  readonly availableWidth: number;
  readonly cardCount: number;
  readonly layout: SavedMacsLayout;
  readonly maxColumns?: number;
}): number {
  if (input.layout === "list" || input.cardCount <= 1) return 1;
  const cap = Math.max(1, input.maxColumns ?? Number.POSITIVE_INFINITY);
  if (cap < 2) return 1;
  // Unmeasured: pair them rather than stack them.
  if (!(input.availableWidth > 0)) return Math.min(2, cap);
  const fit = Math.floor(
    (input.availableWidth + SAVED_MACS_GRID_GAP) /
      (SAVED_MACS_GRID_MIN_CARD_WIDTH + SAVED_MACS_GRID_GAP),
  );
  if (fit < 2) return 1;
  const evenFit = fit - (fit % 2);
  // An even row of cards, never more columns than there are cards to fill them.
  const evenCards = input.cardCount - (input.cardCount % 2);
  return Math.max(1, Math.min(evenFit, evenCards, cap));
}

/** One card's width in a grid of `columns`, or undefined before the width is known. */
export function savedMacsCardWidth(availableWidth: number, columns: number): number | undefined {
  if (!(availableWidth > 0)) return undefined;
  if (columns <= 1) return Math.floor(availableWidth);
  return Math.floor((availableWidth - SAVED_MACS_GRID_GAP * (columns - 1)) / columns);
}

/** One saved row may say Online now only when its own peer ID is in the live
 * set, never a name. No peer, a non-saved row or a cleared set shows nothing. */
export function isOnlineNow(
  row: Pick<Row, "peer" | "state">,
  online: ReadonlySet<string> | null,
): boolean {
  return row.state === "saved" && row.peer !== undefined && online !== null && online.has(row.peer);
}

/**
 * The saved Mac a native refusal is about, when the list can name exactly one:
 * a duplicate is an existing saved row, a re-pair is a retired one. An
 * ambiguous list names none rather than guessing; the person still lands on
 * Saved Macs.
 */
export function savedMacForRefusal(
  code: "duplicate" | "re-pair-required",
  rows: readonly Row[],
): Row | null {
  const state = code === "duplicate" ? "saved" : "re-pair-required";
  const matching = rows.filter((row) => row.state === state);
  return matching.length === 1 ? (matching[0] ?? null) : null;
}

/** A saved row a pairing error asks the list to reveal once it has read it. */
export type SavedMacIntent = {
  readonly kind: "show";
  readonly macId: string;
  readonly revision: string;
};

let pendingIntent: SavedMacIntent | null = null;

export function beginSavedMacIntent(intent: SavedMacIntent): SavedMacIntent {
  pendingIntent = intent;
  return intent;
}

export function takeSavedMacIntent(): SavedMacIntent | null {
  const current = pendingIntent;
  pendingIntent = null;
  return current;
}

// Navigation preserves the nested object. Restored parameters and links cannot recreate its identity.
let pending: HomeSelection | null = null;
let presses = 0;

export function beginView(row: Row, intent?: ViewIntent): HomeSelection {
  pending = Object.freeze({
    macId: row.macId,
    revision: row.revision,
    macName: row.name,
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
