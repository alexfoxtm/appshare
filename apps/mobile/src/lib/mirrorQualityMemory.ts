/**
 * This device's remembered quality picks per Mac and row, from the last
 * value the Mac confirmed. Preselection only: opening the Display card never
 * sends one, and Auto drops the entry. Pure helpers; storage lives in
 * mobile-preferences.
 */

export type MirrorQualityRow = "maxFPS" | "captureScale";

export type MirrorQualityMemory = Partial<Record<MirrorQualityRow, number>>;

export type MirrorQualityMap = Readonly<Record<string, MirrorQualityMemory>>;

const ROWS: readonly MirrorQualityRow[] = ["maxFPS", "captureScale"];

function isPick(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value) && value > 0;
}

/** Keep only positive picks for known rows, keyed by non-empty Mac ids. */
export function sanitizeMirrorQualityMap(value: unknown): MirrorQualityMap | undefined {
  if (typeof value !== "object" || value === null) return undefined;
  const entries = Object.entries(value).flatMap(([macId, memory]) => {
    if (macId.length === 0 || typeof memory !== "object" || memory === null) return [];
    const picks: { -readonly [Row in MirrorQualityRow]?: number } = {};
    for (const row of ROWS) {
      const pick = (memory as Record<string, unknown>)[row];
      if (isPick(pick)) picks[row] = pick;
    }
    return Object.keys(picks).length > 0 ? [[macId, picks] as const] : [];
  });
  return entries.length > 0 ? Object.fromEntries(entries) : undefined;
}

/**
 * The map with one Mac's row remembered (`value`) or forgotten (null, Auto).
 * The return is identical to the input when there is nothing new to save.
 */
export function rememberMirrorQuality(
  current: MirrorQualityMap | undefined,
  macId: string,
  row: MirrorQualityRow,
  value: number | null,
): MirrorQualityMap | undefined {
  if (macId.length === 0) return current;
  const existing = current?.[macId];
  if (value === null) {
    if (existing === undefined || existing[row] === undefined) return current;
    const { [row]: _dropped, ...rest } = existing;
    const next: Record<string, MirrorQualityMemory> = { ...current };
    if (Object.keys(rest).length === 0) delete next[macId];
    else next[macId] = rest;
    return next;
  }
  if (!isPick(value) || existing?.[row] === value) return current;
  return { ...current, [macId]: { ...existing, [row]: value } };
}

/**
 * The map without one Mac's entry. An unknown Mac (or no map) changes
 * nothing: the return is identical to the input.
 */
export function forgetMirrorMacQuality(
  current: MirrorQualityMap | undefined,
  macId: string,
): MirrorQualityMap | undefined {
  if (current === undefined || !(macId in current)) return current;
  const next = { ...current };
  delete next[macId];
  return next;
}
