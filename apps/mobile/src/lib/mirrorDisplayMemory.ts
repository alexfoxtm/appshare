/**
 * One Mac's remembered display: the last successfully shared display id per
 * paired Mac. Preselection only — the Display card marks the remembered row
 * selected when nothing is shared yet and never shares it automatically.
 * Removing the pairing forgets its entry.
 *
 * Pure map helpers with no imports, so the saved-Macs list and the Mirror
 * route can use them without pulling the app runtime chain into their
 * render graphs. Storage itself lives in mobile-preferences.
 */

export type MirrorDisplayMap = Readonly<Record<string, string>>;

/** Keep only non-empty display ids keyed by non-empty Mac ids. */
export function sanitizeMirrorDisplayMap(value: unknown): MirrorDisplayMap | undefined {
  if (typeof value !== "object" || value === null) return undefined;
  const entries = Object.entries(value).filter(
    (entry): entry is [string, string] =>
      typeof entry[0] === "string" &&
      entry[0].length > 0 &&
      typeof entry[1] === "string" &&
      entry[1].length > 0,
  );
  return entries.length > 0 ? Object.fromEntries(entries) : undefined;
}

/**
 * The map with one Mac's pick remembered. Empty identities change nothing:
 * the return is identical to the input when there is nothing new to save.
 */
export function rememberMirrorDisplay(
  current: MirrorDisplayMap | undefined,
  macId: string,
  displayId: string,
): MirrorDisplayMap | undefined {
  if (macId.length === 0 || displayId.length === 0) return current;
  if (current?.[macId] === displayId) return current;
  return { ...current, [macId]: displayId };
}

/**
 * The map without one Mac's entry. An unknown Mac (or no map) changes
 * nothing: the return is identical to the input.
 */
export function forgetMirrorMacDisplay(
  current: MirrorDisplayMap | undefined,
  macId: string,
): MirrorDisplayMap | undefined {
  if (current === undefined || !(macId in current)) return current;
  const next = { ...current };
  delete next[macId];
  return next;
}
