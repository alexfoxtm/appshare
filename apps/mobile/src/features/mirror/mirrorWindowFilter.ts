/**
 * The stage window chooser's pure model: the Mac's one flat window list
 * narrowed by a search query and one app filter, its counts and the column
 * plan. Nothing here reads a session, a platform or a translation.
 */

import type { WindowChoice } from "../../../modules/appshare-mirror/src/index.ts";

/** The Mac publishes at most this many windows; the list is cut silently there. */
export const WINDOW_LIST_CAP = 64;

/** Space between two chooser columns, on the design's 332 pt basis. */
export const WINDOW_CHOOSER_GAP = 12;

/** From this text size the row stacks its slot above the title. */
export const WINDOW_CHOOSER_STACK_FONT_SCALE = 1.6;

/** One app's filter chip, in the Mac's own list order, with its window count. */
export type WindowAppFilter = {
  readonly app: string;
  readonly count: number;
};

/** One row: a window, the title it draws (duplicates numbered from the second) and its muted second line. */
export type WindowChooserRow = {
  readonly choice: WindowChoice;
  readonly title: string;
  readonly subtitle: string | null;
};

/** App filters for the Mac's list: first appearance wins, "All" is the caller's. */
export function windowAppFilters(choices: readonly WindowChoice[]): WindowAppFilter[] {
  const counts = new Map<string, number>();
  for (const choice of choices) {
    const app = choice.app.trim();
    if (app === "") continue;
    counts.set(app, (counts.get(app) ?? 0) + 1);
  }
  return [...counts].map(([app, count]) => ({ app, count }));
}

function matchesQuery(choice: WindowChoice, needle: string): boolean {
  if (needle === "") return true;
  return [choice.title, choice.app].some((part) => part.toLocaleLowerCase().includes(needle));
}

/**
 * The rows both the app filter and the search keep, in the Mac's order.
 * Search covers title and app over the whole frozen list: there are no pages.
 * Numbering happens before this, so a duplicate keeps its number when
 * narrowed.
 */
export function visibleWindowRows(
  rows: readonly WindowChooserRow[],
  filters: { readonly query: string; readonly app: string | null },
): WindowChooserRow[] {
  const needle = filters.query.trim().toLocaleLowerCase();
  return rows.filter(
    ({ choice }) =>
      (filters.app === null || choice.app.trim() === filters.app) && matchesQuery(choice, needle),
  );
}

/**
 * Rows with a stable two-line title. A second window with the same app and
 * title is numbered (" · 2", also spoken); a blank title falls back to its app.
 */
export function windowChooserRows(choices: readonly WindowChoice[]): WindowChooserRow[] {
  const seen = new Map<string, number>();
  return choices.map((choice) => {
    const app = choice.app.trim();
    const base = choice.title.trim() || app;
    const key = `${app}\u0000${base}`;
    const occurrence = (seen.get(key) ?? 0) + 1;
    seen.set(key, occurrence);
    const subtitle = [app === base ? "" : app, choice.detail?.trim() ?? ""]
      .filter(Boolean)
      .join(" · ");
    return {
      choice,
      title: occurrence === 1 ? base : `${base} · ${occurrence}`,
      subtitle: subtitle === "" ? null : subtitle,
    };
  });
}

/**
 * Columns the list may draw: the design's floor((width + gap) / 332), from 1
 * to 3, with the minimum column growing with the text size up to 1.5×.
 */
export function windowChooserColumns(input: {
  readonly width: number;
  readonly fontScale: number;
}): number {
  if (!(input.width > 0)) return 1;
  const scale = Math.min(1.5, Math.max(1, input.fontScale));
  const minColumn = 332 * scale;
  return Math.max(1, Math.min(3, Math.floor((input.width + WINDOW_CHOOSER_GAP) / minColumn)));
}

/** What the count line reports; the component holds the words. */
export type WindowCountLine =
  | { readonly kind: "total"; readonly count: number }
  | { readonly kind: "narrowed"; readonly shown: number; readonly total: number }
  | { readonly kind: "capped"; readonly count: number };

/** One count line: narrowed first, then the silent cap, then the plain total. */
export function windowCountLine(input: {
  readonly total: number;
  readonly shown: number;
}): WindowCountLine {
  if (input.shown < input.total) {
    return { kind: "narrowed", shown: input.shown, total: input.total };
  }
  if (input.total >= WINDOW_LIST_CAP) return { kind: "capped", count: input.total };
  return { kind: "total", count: input.total };
}
