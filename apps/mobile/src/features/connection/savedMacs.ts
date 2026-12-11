/** Saved Macs for the Mirror entry, read from the native pairing store's
 * `getMacs` authority: only the stable id and the display label cross, never
 * a pin, key, token or connection state. */

export type SavedMac = {
  readonly macId: string;
  /** Display label only; never authorization. */
  readonly name: string;
};

const FALLBACK_NAME = "Saved Mac";

/**
 * Parse the native JSON (`[{ peer, macId, name }]`). Anything malformed is
 * dropped rather than guessed: a row without a non-empty `macId` is not a
 * Mac, extra fields are ignored, and duplicate identifiers appear once.
 */
export function parseSavedMacs(raw: unknown): SavedMac[] {
  if (typeof raw !== "string") return [];
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return [];
  }
  if (!Array.isArray(value)) return [];
  const seen = new Set<string>();
  const macs: SavedMac[] = [];
  for (const row of value) {
    if (typeof row !== "object" || row === null) continue;
    const { macId, name } = row as { macId?: unknown; name?: unknown };
    if (typeof macId !== "string" || macId.length === 0 || seen.has(macId)) continue;
    seen.add(macId);
    macs.push({
      macId,
      name: typeof name === "string" && name.trim().length > 0 ? name : FALLBACK_NAME,
    });
  }
  return macs;
}
