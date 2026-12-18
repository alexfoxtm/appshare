/**
 * One Mac's remembered display: the last successfully shared display id per paired Mac.
 * Preselection only: the Display card marks the remembered row selected when nothing is
 * shared yet and never shares it automatically. Removing the pairing forgets it.
 */

import { forgetMirrorMacQuality } from "./mirrorQualityMemory";
import { forgetMirrorMacZoomMode } from "./mirrorZoomMemory";
import type * as MobilePreferences from "../persistence/mobile-preferences";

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

/** The device-side outcome of a confirmed pairing removal. */
export type MacRemovalStatus = "forgotten" | "stale" | "managed-elsewhere" | "storage-failure";

/**
 * Whether a removal result must also forget the Mac's remembered display.
 * Only a confirmed `forgotten` removal forgets: a stale pairing, a
 * network-managed row or a failed removal keeps its pick.
 */
export function shouldForgetMirrorDisplayOnRemoval(status: MacRemovalStatus): boolean {
  return status === "forgotten";
}

/**
 * Forget one removed Mac's display, quality and Fit/Fill picks through the preferences store
 * in one transaction. Resolves true when an entry was dropped, false when nothing was
 * remembered; rejects when the write fails, as the pairing itself is already gone.
 */
export async function forgetMirrorDisplayAfterRemoval(options: {
  readonly macId: string;
  readonly updatePreferences: (
    transform: (current: MobilePreferences.Preferences) => Partial<MobilePreferences.Preferences>,
  ) => Promise<unknown>;
}): Promise<boolean> {
  let forgotten = false;
  await options.updatePreferences((current) => {
    const nextDisplay = forgetMirrorMacDisplay(current.mirrorLastDisplayByMac, options.macId);
    const displayDropped = nextDisplay !== current.mirrorLastDisplayByMac;
    const nextQuality = forgetMirrorMacQuality(current.mirrorQualityByMac, options.macId);
    const qualityDropped = nextQuality !== current.mirrorQualityByMac;
    const nextZoomMode = forgetMirrorMacZoomMode(current.mirrorZoomModeByMac, options.macId);
    const zoomModeDropped = nextZoomMode !== current.mirrorZoomModeByMac;
    forgotten = displayDropped || qualityDropped || zoomModeDropped;
    if (!forgotten) return {};
    return {
      ...(displayDropped ? { mirrorLastDisplayByMac: nextDisplay } : {}),
      ...(qualityDropped ? { mirrorQualityByMac: nextQuality } : {}),
      ...(zoomModeDropped ? { mirrorZoomModeByMac: nextZoomMode } : {}),
    };
  });
  return forgotten;
}
