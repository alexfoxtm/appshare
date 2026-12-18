/**
 * One Mac's remembered Fit or Fill switch choice, from the last press. Preselection only: a
 * reconnect starts in it, and it never carries the pan or zoom. Removing the pairing forgets it.
 * Pure helpers; storage lives in mobile-preferences.
 */

import type { MirrorZoomMode } from "../features/mirror/mirrorZoomMode";

export type MirrorZoomModeMap = Readonly<Record<string, MirrorZoomMode>>;

/** Keep only Fit or Fill entries keyed by non-empty Mac ids. */
export function sanitizeMirrorZoomModeMap(value: unknown): MirrorZoomModeMap | undefined {
  if (typeof value !== "object" || value === null) return undefined;
  const entries = Object.entries(value).filter(
    (entry): entry is [string, MirrorZoomMode] =>
      entry[0].length > 0 && (entry[1] === "fit" || entry[1] === "fill"),
  );
  return entries.length > 0 ? Object.fromEntries(entries) : undefined;
}

/**
 * The map with one Mac's mode remembered. Empty identities change nothing:
 * the return is identical to the input when there is nothing new to save.
 */
export function rememberMirrorZoomMode(
  current: MirrorZoomModeMap | undefined,
  macId: string,
  mode: MirrorZoomMode,
): MirrorZoomModeMap | undefined {
  if (macId.length === 0) return current;
  if (current?.[macId] === mode) return current;
  return { ...current, [macId]: mode };
}

/**
 * The map without one Mac's entry. An unknown Mac (or no map) changes
 * nothing: the return is identical to the input.
 */
export function forgetMirrorMacZoomMode(
  current: MirrorZoomModeMap | undefined,
  macId: string,
): MirrorZoomModeMap | undefined {
  if (current === undefined || !(macId in current)) return current;
  const next = { ...current };
  delete next[macId];
  return next;
}
