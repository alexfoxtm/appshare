/**
 * Where a Mirror notice may sit: a compact banner at the top of the stream and,
 * once a control notice settles, a status chip against the bar. Both stay
 * inside the safe top and the stream's upper third, so the notice can never
 * cover the bottom third of the picture.
 */

import type { MirrorPanelPadding, MirrorRect } from "./mirrorLayout.ts";

/** The banner keeps the same 12 pt breathing room as the zoom chip. */
export const MIRROR_NOTICE_INSET = 12;
/** How long a control notice stays a banner before it becomes a chip. */
export const MIRROR_CONTROL_COLLAPSE_MS = 4_000;
/** The settled chip: one short line, never a second row. */
export const MIRROR_NOTICE_CHIP_HEIGHT = 28;
export const MIRROR_NOTICE_CHIP_MAX_WIDTH = 220;
/** The chip sits this far off the bar it belongs to. */
const MIRROR_NOTICE_BAR_GAP = 8;

/** The chrome the settled chip attaches to: the top bar or an edge bar. */
export type MirrorNoticeBar =
  | { readonly edge: "top"; readonly rect: MirrorRect }
  | { readonly edge: "left" | "right"; readonly rect: MirrorRect };

export type MirrorNoticeLayout = {
  /** The banner's container, top-aligned inside the stream's upper third. */
  readonly banner: MirrorRect;
  /** The settled status chip, against the bar. */
  readonly chip: MirrorRect;
};

function clamp(value: number, min: number, max: number): number {
  return Math.min(Math.max(value, min), Math.max(min, max));
}

export function deriveMirrorNoticeLayout(input: {
  readonly picture: MirrorRect;
  readonly padding: MirrorPanelPadding;
  readonly safeTop: number;
  readonly bar: MirrorNoticeBar | null;
}): MirrorNoticeLayout {
  const { picture, padding, bar } = input;
  const pictureBottom = picture.y + picture.height;
  const top = Math.max(picture.y + padding.top, clamp(input.safeTop, 0, pictureBottom));
  const floor = Math.max(top, pictureBottom - padding.bottom);
  // The upper third is the strongest reading of "never the bottom third":
  // the notice may grow only until the picture's lower two thirds begin.
  const band = Math.max(0, (floor - top) / 3);
  const inset = band >= MIRROR_NOTICE_INSET * 2 + 20 ? MIRROR_NOTICE_INSET : 0;
  const left = picture.x + padding.left + inset;
  const right = picture.x + picture.width - padding.right - inset;
  const width = Math.max(0, right - left);
  const banner: MirrorRect = {
    x: Math.min(left, right),
    y: top + inset,
    width,
    height: Math.max(0, band - inset * 2),
  };

  const chipWidth = Math.min(MIRROR_NOTICE_CHIP_MAX_WIDTH, width);
  const chipHeight = Math.min(MIRROR_NOTICE_CHIP_HEIGHT, banner.height);
  let chipX: number;
  let chipY: number;
  if (bar !== null && bar.edge === "top") {
    chipX = bar.rect.x + bar.rect.width - chipWidth - inset;
    chipY = bar.rect.y + bar.rect.height + MIRROR_NOTICE_BAR_GAP;
  } else if (bar !== null) {
    chipX =
      bar.edge === "left"
        ? bar.rect.x + bar.rect.width + MIRROR_NOTICE_BAR_GAP
        : bar.rect.x - chipWidth - MIRROR_NOTICE_BAR_GAP;
    chipY = top + inset;
  } else {
    chipX = right - chipWidth;
    chipY = top + inset;
  }
  const chip: MirrorRect = {
    x: clamp(chipX, banner.x, Math.max(banner.x, banner.x + banner.width - chipWidth)),
    y: clamp(chipY, banner.y, Math.max(banner.y, banner.y + banner.height - chipHeight)),
    width: chipWidth,
    height: chipHeight,
  };
  return { banner, chip };
}
