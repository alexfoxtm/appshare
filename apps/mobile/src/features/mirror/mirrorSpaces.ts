/**
 * Mirror Spaces: validate the host's offer, capture what the sheet showed,
 * and hand one selection back to the native owner (round 1/3).
 *
 * The offer is native state, never invented here: `revision` is the host's
 * opaque lowercase-UUID generation for one published order, `current` is the
 * desktop shown now, and `ids` are Mission Control's order. Every id stays a
 * decimal string, because a UInt64 does not fit a JS number exactly; nothing
 * in this file parses an id as a number.
 *
 * Scope stays native. A selection carries only the revision it was displayed
 * with and the chosen id. The later owner-bound kind-28 `selectSpace` call
 * resolves the control grant itself, so no grant token is exposed, accepted
 * or stored here.
 */

import type { Spaces } from "../../../modules/appshare-mirror/src/index.ts";

/** Mirrors `ViewerMirrorState.Spaces.maxCount` on the host. */
export const MIRROR_SPACES_MAX = 32;

/** One row's chip: the iOS 44 pt minimum; Android scales through its own sizing. */
export const MIRROR_SPACE_CHIP_MIN_WIDTH = 44;
export const MIRROR_SPACE_CHIP_GAP = 8;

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
 * The offer when it is whole and current, else null. Mirrors the host's
 * `Spaces.valid`: lowercase-UUID revision, 1..32 ordered unique ids, every id
 * canonical, and `current` among them. The returned copy is detached from the
 * caller's array so a later native update cannot rewrite what was displayed.
 */
export function validSpaces(spaces: Spaces | null | undefined): Spaces | null {
  if (spaces == null) return null;
  const { revision, current, ids } = spaces;
  if (!isLowercaseUUID(revision)) return null;
  if (!Array.isArray(ids) || ids.length === 0 || ids.length > MIRROR_SPACES_MAX) return null;
  if (!ids.every(isSpaceId)) return null;
  if (new Set(ids).size !== ids.length) return null;
  if (typeof current !== "string" || !ids.includes(current)) return null;
  return { revision, current, ids: [...ids] };
}

/**
 * Whether the compact affordance may appear at all: a real native capability
 * plus a valid current offer. A missing capability or offer hides it; it is
 * never shown disabled and never filled with a guess.
 */
export function canOfferSpaces(
  spaces: Spaces | null | undefined,
  canSelect: boolean | undefined,
): boolean {
  return canSelect === true && validSpaces(spaces) !== null;
}

/**
 * The immutable values a tap displayed: the offer's revision and current
 * desktop, and the desktop chosen. Kept private to the confirmation; the
 * handoff below drops `current`.
 */
export type MirrorSpaceCapture = {
  readonly revision: string;
  readonly current: string;
  readonly space: string;
};

/**
 * What a later owner-bound native call receives: the gesture and the exact
 * revision it was displayed with. No scope, no display, no success claim.
 */
export type MirrorSpaceSelection = {
  readonly kind: "selectSpace";
  readonly revision: string;
  readonly space: string;
};

/**
 * Capture the displayed revision and space at tap time. Null when the row
 * could not act: an invalid offer, an id that is not listed, or the desktop
 * already shown. The capture is frozen so nothing after the tap can rewrite
 * what the person saw.
 */
export function captureSpace(
  spaces: Spaces | null | undefined,
  space: string,
): MirrorSpaceCapture | null {
  const offer = validSpaces(spaces);
  if (offer === null || !offer.ids.includes(space) || space === offer.current) return null;
  return Object.freeze({ revision: offer.revision, current: offer.current, space });
}

/**
 * Confirm at handoff time: the capability is still current and interactive,
 * and the host's authorization is untouched since the capture (same revision,
 * same current desktop, the chosen desktop still listed and still not shown).
 * Returns the narrow selection to hand native, or null; it never reports
 * success on its own.
 */
export function confirmSpace(
  captured: MirrorSpaceCapture,
  live: Spaces | null | undefined,
  canSelect: boolean | undefined,
): MirrorSpaceSelection | null {
  if (canSelect !== true) return null;
  const offer = validSpaces(live);
  if (offer === null) return null;
  if (offer.revision !== captured.revision || offer.current !== captured.current) return null;
  if (captured.space === offer.current || !offer.ids.includes(captured.space)) return null;
  return Object.freeze({
    kind: "selectSpace",
    revision: captured.revision,
    space: captured.space,
  });
}

/** 1-based desktop number for a label, from Mission Control's order only. */
export function spaceNumber(spaces: Spaces | null | undefined, space: string): number | null {
  const offer = validSpaces(spaces);
  const index = offer === null ? -1 : offer.ids.indexOf(space);
  return index < 0 ? null : index + 1;
}

/**
 * Horizontal row metrics. A narrow window scrolls the row instead of
 * clipping a chip or widening the popover; a wide one fits every chip.
 * Keyboard and safe-area insets belong to the incumbent popover and sheet,
 * so this row adds no inset of its own.
 */
export function spacesRowLayout(input: {
  readonly availableWidth: number;
  readonly count: number;
}): { readonly contentWidth: number; readonly scrolls: boolean } {
  const count = Math.max(0, Math.min(MIRROR_SPACES_MAX, Math.trunc(input.count)));
  const contentWidth =
    count === 0 ? 0 : count * MIRROR_SPACE_CHIP_MIN_WIDTH + (count - 1) * MIRROR_SPACE_CHIP_GAP;
  const width = Number.isFinite(input.availableWidth) ? Math.max(0, input.availableWidth) : 0;
  return { contentWidth, scrolls: contentWidth > width };
}
