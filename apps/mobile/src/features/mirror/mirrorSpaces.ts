/**
 * Mirror Spaces: validate the host offer, snapshot a choice, shape the
 * native-owned request. Ids stay decimal strings, never JS numbers; scope
 * never enters JS.
 */

import type { Spaces } from "../../../modules/appshare-mirror/src/index.ts";

/** Mirrors `ViewerMirrorState.Spaces.maxCount` on the host. */
export const MIRROR_SPACES_MAX = 32;

/** One row's chip: the iOS 44 pt minimum; Android passes its scaled target in. */
export const MIRROR_SPACE_CHIP_MIN_WIDTH = 44;
export const MIRROR_SPACE_CHIP_GAP = 8;
/** Horizontal content padding of the strip. */
export const MIRROR_SPACES_ROW_PADDING = 8;

/** JS consumer bound of the opaque ownership identity, not a native contract. */
export const MIRROR_SPACE_OWNERSHIP_MAX = 128;

const MAX_UINT64 = "18446744073709551615";
const LOWER_UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const CANONICAL_UINT64 = /^[1-9][0-9]*$/;

/** Same rule as the host's `WindowPickerMessage.isLowercaseUUID`. */
export function isLowercaseUUID(value: unknown): value is string {
  return typeof value === "string" && LOWER_UUID.test(value);
}

/**
 * A canonical positive UInt64 decimal string: digits only, no leading zero,
 * at most 2^64-1. Compared as text against the maximum, never as a number.
 */
export function isSpaceId(value: unknown): value is string {
  if (typeof value !== "string" || !CANONICAL_UINT64.test(value)) return false;
  return value.length < 20 || (value.length === 20 && value <= MAX_UINT64);
}

/**
 * Opaque identity a native consumer mints for one attachment (session,
 * display, grant). JS only carries it: it never parses it and never treats
 * it as the grant itself.
 */
export function isSpaceOwnership(value: unknown): value is string {
  return (
    typeof value === "string" && value.length > 0 && value.length <= MIRROR_SPACE_OWNERSHIP_MAX
  );
}

/**
 * The host offer when whole and current, else null (same rule as
 * `Spaces.valid`); the copy is dense and detached from the native array.
 */
export function validSpaces(spaces: Spaces | null | undefined): Spaces | null {
  if (spaces == null) return null;
  const { revision, current, ids } = spaces;
  if (!isLowercaseUUID(revision)) return null;
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > MIRROR_SPACES_MAX) return null;
  const ordered = Array.from(ids);
  if (!ordered.every(isSpaceId)) return null;
  if (new Set(ordered).size !== ordered.length) return null;
  if (typeof current !== "string" || !ordered.includes(current)) return null;
  // Only the Mac's exact marker crosses; anything else is no marker.
  return {
    revision,
    current,
    ids: ordered,
    ...(spaces.consentSwitch === 1 ? { consentSwitch: 1 as const } : {}),
  };
}

/**
 * Whether the compact chooser may appear: native capability plus a valid
 * offer the Mac marked for this viewer with at least two desktops. Never
 * shown disabled or guessed.
 */
export function canOfferSpaces(
  spaces: Spaces | null | undefined,
  canSelect: boolean | undefined,
): boolean {
  if (canSelect !== true) return false;
  const offer = validSpaces(spaces);
  return offer !== null && offer.consentSwitch === 1 && offer.ids.length >= 2;
}

/**
 * The immutable values a tap displayed: the native ownership identity, the
 * offer's revision and current desktop, and the desktop chosen.
 */
export type MirrorSpaceSnapshot = {
  readonly ownership: string;
  readonly revision: string;
  readonly current: string;
  readonly space: string;
};

/**
 * Capture what the row displayed at tap time. Null when it could not act: an
 * invalid offer, no ownership identity, an id that is not listed, or the
 * desktop already shown. The snapshot is frozen so nothing after the tap can
 * rewrite what the person saw.
 */
export function captureSpace(
  spaces: Spaces | null | undefined,
  space: string,
  ownership: string | undefined,
): MirrorSpaceSnapshot | null {
  const offer = validSpaces(spaces);
  if (offer === null || offer.consentSwitch !== 1) return null;
  if (!offer.ids.includes(space) || space === offer.current) return null;
  if (!isSpaceOwnership(ownership)) return null;
  return Object.freeze({
    ownership,
    revision: offer.revision,
    current: offer.current,
    space,
  });
}

/**
 * The downstream intent: native ownership plus the seen revision and
 * desktop. Only the native owner authorizes admission.
 */
/**
 * Native send-time contract (unowned here): mint a fresh ownership per
 * attach, display, grant generation and epoch; compare it exactly at
 * admission after re-reading the live offer, control/pause and fence;
 * retire queued work on replacement and admit one request at a time.
 */
export type MirrorSpaceRequest = {
  readonly kind: "selectSpace";
  readonly ownership: string;
  readonly revision: string;
  readonly space: string;
};

/** Shape the frozen request from a captured snapshot. */
export function requestSpace(snapshot: MirrorSpaceSnapshot): MirrorSpaceRequest {
  return Object.freeze({
    kind: "selectSpace",
    ownership: snapshot.ownership,
    revision: snapshot.revision,
    space: snapshot.space,
  });
}

/**
 * The owner's answer: sent, stale or unavailable. Sent means dispatch only;
 * a switch is only a later host offer, and unavailable is not an error line
 * the UI invents.
 */
export type MirrorSpaceAdmission =
  | { readonly outcome: "sent" }
  | { readonly outcome: "stale" }
  | { readonly outcome: "unavailable" };

/**
 * Whether an admission may show the stale note: only stale does. Sent is
 * dispatch only and unavailable is not an error line this UI invents.
 */
export function showsStaleNote(admission: MirrorSpaceAdmission | null | undefined): boolean {
  return admission?.outcome === "stale";
}

/** 1-based desktop number for a label, from Mission Control's order only. */
export function spaceNumber(spaces: Spaces | null | undefined, space: string): number | null {
  const offer = validSpaces(spaces);
  const index = offer === null ? -1 : offer.ids.indexOf(space);
  return index < 0 ? null : index + 1;
}

/** Strip metrics: narrow widths scroll, wide fit; padding included, no insets. */
export function spacesRowLayout(input: {
  readonly availableWidth: number;
  readonly count: number;
  /** Android passes its scaled 48+ target; iOS keeps the 44 pt default. */
  readonly chipWidth?: number;
}): { readonly contentWidth: number; readonly scrolls: boolean } {
  const count = Math.max(0, Math.min(MIRROR_SPACES_MAX, Math.trunc(input.count)));
  const chipWidth =
    input.chipWidth !== undefined && Number.isFinite(input.chipWidth) && input.chipWidth > 0
      ? input.chipWidth
      : MIRROR_SPACE_CHIP_MIN_WIDTH;
  const contentWidth =
    count === 0
      ? 0
      : count * chipWidth + (count - 1) * MIRROR_SPACE_CHIP_GAP + 2 * MIRROR_SPACES_ROW_PADDING;
  const width = Number.isFinite(input.availableWidth) ? Math.max(0, input.availableWidth) : 0;
  return { contentWidth, scrolls: contentWidth > width };
}

/**
 * Conservative minimum widths of the capsule's parts at the default type
 * scale, in layout units. Used by `spacesShortcutFits` (may Spaces join
 * the row?): one width model, so the shortcut proof and the rendered row
 * cannot disagree. Disconnect is counted at its full word; the Display name
 * is budgeted at its cap.
 */
export const CAPSULE_SIDE_PADDING = 24;
export const CAPSULE_GAP = 8;
export const CAPSULE_DISPLAY_CHIP = 72;
export const CAPSULE_DISPLAY_NAME = 128;
/** The compact Fit/Fill switch: two short segments, their padding and the track. */
export const CAPSULE_ZOOM_SWITCH = 112;
/** Input-mode switch (icon, gap, mode word, px-3), present only with a live full-display grant. */
export const CAPSULE_INPUT_MODE_CHIP = 148;
export const CAPSULE_DIVIDER = 1;
export const CAPSULE_DISCONNECT_CHIP = 124;
export const CAPSULE_DISCONNECT_LEAD = 8;
/** Android's 48 dp minimum; iOS is 44, so this over-reserves by 4. */
export const MIRROR_SPACES_SHORTCUT_WIDTH = 48;

/**
 * Whether the shortcut provably fits the capsule's own pane width beside
 * Display, the zoom switch and Disconnect; a one-desktop offer never qualifies.
 */
export function spacesShortcutFits(input: {
  /** The capsule's own pane width: book side, tabletop deck or floating cap. */
  readonly availableWidth: number;
  readonly labels: boolean;
  readonly zoomSwitch: boolean;
  readonly spaceCount: number;
  /** The input-mode switch shares the row. */
  readonly inputMode?: boolean;
}): boolean {
  if (input.spaceCount < 2) return false;
  const controls = 4 + (input.zoomSwitch ? 1 : 0) + (input.inputMode === true ? 1 : 0); // display, spaces, [input], [zoom], divider, disconnect
  const required =
    CAPSULE_SIDE_PADDING +
    CAPSULE_DISPLAY_CHIP +
    (input.labels ? CAPSULE_DISPLAY_NAME : 0) +
    MIRROR_SPACES_SHORTCUT_WIDTH +
    (input.inputMode === true ? CAPSULE_INPUT_MODE_CHIP : 0) +
    (input.zoomSwitch ? CAPSULE_ZOOM_SWITCH : 0) +
    CAPSULE_DIVIDER +
    CAPSULE_DISCONNECT_CHIP +
    CAPSULE_DISCONNECT_LEAD +
    (controls - 1) * CAPSULE_GAP;
  const width = Number.isFinite(input.availableWidth) ? input.availableWidth : 0;
  return width >= required;
}

/**
 * The Display menu's Spaces row eligibility: the offer itself, at every
 * width. Ownership proves a live whole-display attachment and the receiver a
 * bound handoff; a running switch keeps the row so its mark stays visible
 * while `canSelect` is false. The row scrolls inside the popover, so it adds
 * no width demand to any other row.
 */
export function spacesMenuModel(input: {
  readonly spaces: Spaces | undefined;
  readonly canSelect: boolean | undefined;
  readonly ownership: string | undefined;
  readonly receiver: boolean;
  readonly switching?: string;
}): { readonly current: number; readonly count: number } | null {
  if (!input.receiver || !isSpaceOwnership(input.ownership)) return null;
  const offer = validSpaces(input.spaces);
  if (offer === null) return null;
  const switching = input.switching !== undefined && offer.ids.includes(input.switching);
  if (!canOfferSpaces(offer, input.canSelect) && !switching) return null;
  return { current: offer.ids.indexOf(offer.current) + 1, count: offer.ids.length };
}

/**
 * The capsule shortcut's whole eligibility as the stage decides it:
 * conservative policy (labels on, normal type) AND proven pane fit AND a
 * real capability with ownership, a multi-desktop offer and a receiver.
 * Returns the shortcut model or null; the sheet keeps Spaces regardless.
 */
export function capsuleSpacesModel(input: {
  readonly spaces: Spaces | undefined;
  readonly canSelect: boolean | undefined;
  readonly ownership: string | undefined;
  readonly receiver: boolean;
  readonly availableWidth: number;
  readonly labels: boolean;
  readonly fontScale: number;
  readonly zoomSwitch: boolean;
  /** The input-mode switch shares the row. */
  readonly inputMode?: boolean;
}): { readonly current: number; readonly count: number } | null {
  if (!input.receiver) return null;
  if (!input.labels || input.fontScale >= 1.5) return null;
  if (!isSpaceOwnership(input.ownership)) return null;
  const offer = validSpaces(input.spaces);
  if (offer === null || !canOfferSpaces(offer, input.canSelect)) return null;
  if (
    !spacesShortcutFits({
      availableWidth: input.availableWidth,
      labels: input.labels,
      zoomSwitch: input.zoomSwitch,
      spaceCount: offer.ids.length,
      inputMode: input.inputMode,
    })
  ) {
    return null;
  }
  return { current: offer.ids.indexOf(offer.current) + 1, count: offer.ids.length };
}
