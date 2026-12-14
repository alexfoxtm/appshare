/**
 * Pure chrome geometry for the Mirror route (rail spec §3): reserved bands
 * first, the mirror picture strictly inside what remains. Galaxy (Android)
 * and iPad (iOS without a vertical division) get the top bar plus corner
 * buttons; only the iPhone Duo gets the right rail. No device names are read.
 */

import type { MirrorHinge, MirrorRect } from "./mirrorLayout.ts";

/** The three chrome classes the spec resolves from platform + hinge. */
export type MirrorChromeDevice = "galaxy" | "ipad" | "duo";

export type MirrorChromeInput = {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  /** The runtime platform: Android is always the Galaxy chrome. */
  readonly platform: "ios" | "android";
  readonly hinge: MirrorHinge | null;
  /**
   * The height the lift still occupies: raised on willShow, held through a
   * shrink or hide, lowered only on didShow/didHide (useMirrorKeyboard).
   */
  readonly keyboardReservedHeight: number;
  /** The measured notice/error banner height; 0 when none is drawn. */
  readonly bannerHeight?: number;
  /** The measured Duo rail stack height; defaults to the full 5-button stack. */
  readonly railStackHeight?: number;
  /** Keys strip toggled on from the overflow menu while the IME is closed. */
  readonly keysOpen?: boolean;
};

export type MirrorChrome = {
  readonly device: MirrorChromeDevice;
  /** One vertical rail on the Duo, one horizontal grammar everywhere else. */
  readonly vertical: boolean;
  /** The slim horizontal bar, or null on the Duo. */
  readonly topBar: MirrorRect | null;
  /** The notice banner band, below the bar (left screen on the Duo). */
  readonly banner: MirrorRect | null;
  /** Reserved strip for the bottom-corner round buttons (zero when collapsed). */
  readonly bottomBand: MirrorRect;
  /** The round keyboard button: bottom-right, in the top bar when short, or the Duo rail's own bottom item (null: the rail owns it). */
  readonly keyboardButton: MirrorRect | null;
  /** True when the ultra-short landscape folded Keyboard into the top bar. */
  readonly keyboardInTopBar: boolean;
  /**
   * The round clipboard button in the bottom-left corner. Null until the
   * native clipboard-send capability exists: no fake or dead button.
   */
  readonly clipboardButton: MirrorRect | null;
  /** The single-row key accessory strip, or null when it is not drawn. */
  readonly keysStrip: MirrorRect | null;
  /** The Duo's 56 pt right rail under the status pill, or null elsewhere. */
  readonly duoRail: MirrorRect | null;
  /**
   * Whether the Duo rail budget holds the full five-button stack (X, divider,
   * Display, overflow, Help, divider, Keyboard). The stage folds Help into
   * the overflow menu only when this is false — never by default.
   */
  readonly duoRailFitsHelp: boolean;
  /** The mirror picture slot: the remainder after every reserved band. */
  readonly content: MirrorRect;
};

const HINGE_CLEARANCE = 8;
const CHROME_GAP = 4;
const BANNER_GAP = 8;
const DUO_STATUS_PILL_ROW = 32;
const DUO_RAIL_WIDTH = 56;
/**
 * The Duo rail's full five-button stack in pt: 6 pt capsule padding on each
 * side + 5 round 44 pt targets + 2 one-pt dividers + 6 four-pt gaps. Help
 * renders only when the rail budget holds exactly this.
 */
const DUO_FULL_STACK = 6 + 6 + 5 * 44 + 2 * 1 + 6 * 4;

function clampNonNegative(value: number): number {
  return Number.isFinite(value) ? Math.max(0, value) : 0;
}

/** The spec's device classes: Android is always the Galaxy chrome. */
export function mirrorChromeDevice(input: {
  readonly platform: "ios" | "android";
  readonly hinge: MirrorHinge | null;
}): MirrorChromeDevice {
  if (input.platform === "android") return "galaxy";
  return input.hinge?.orientation === "vertical" ? "duo" : "ipad";
}

/**
 * The reserved bands and the picture slot: top bar, banner under it, bottom
 * reservation (IME accessory row, keys strip or corner band), tabletop hinge,
 * then what is left. The Duo reserves the right rail and gives the picture the
 * left screen.
 */
export function deriveMirrorChrome(input: MirrorChromeInput): MirrorChrome {
  const { window: size, safeArea: safe, hinge } = input;
  const w = clampNonNegative(size.width);
  const h = clampNonNegative(size.height);
  const device = mirrorChromeDevice(input);
  const android = input.platform === "android";
  const keyboard = clampNonNegative(input.keyboardReservedHeight);
  const keyboardTop = h - Math.max(keyboard, safe.bottom);
  const bannerHeight = clampNonNegative(input.bannerHeight ?? 0);

  if (device === "duo") {
    const crease = hinge as MirrorHinge;
    const creaseLeft = crease.rect.x - HINGE_CLEARANCE;
    const railX = Math.max(safe.left, w - safe.right - 8 - DUO_RAIL_WIDTH);
    const railTop = safe.top + DUO_STATUS_PILL_ROW + 8;
    const banner: MirrorRect | null =
      bannerHeight > 0
        ? {
            x: safe.left + 12,
            y: safe.top + 8,
            width: Math.max(0, creaseLeft - safe.left - 24),
            height: bannerHeight,
          }
        : null;
    const contentTop = banner === null ? safe.top : banner.y + banner.height + BANNER_GAP;
    // An open IME docks the single-row accessory strip above it; an explicit
    // Keys toggle docks the same strip at the bottom deck. Either way the
    // picture ends above the strip.
    const stripHeight = 44;
    const openKeys = input.keysOpen === true;
    const stripY =
      keyboard > 0
        ? Math.max(0, keyboardTop - stripHeight)
        : openKeys
          ? h - Math.max(safe.bottom, 8) - stripHeight
          : -1;
    const keysStrip: MirrorRect | null =
      (keyboard > 0 || openKeys) && stripY >= contentTop
        ? { x: safe.left, y: stripY, width: Math.max(0, w - safe.left - safe.right), height: stripHeight }
        : null;
    // The rail budgets below the status pill but above everything reserved
    // lower down: the strip (when drawn) caps the rail so the two never
    // overlap. The rail clamps to that budget; its capsule scrolls inside it.
    const railBottom =
      keysStrip === null ? Math.min(h - safe.bottom, h - keyboard) : stripY - CHROME_GAP;
    const railLimit = railBottom - 8 - railTop;
    const stack = clampNonNegative(input.railStackHeight ?? DUO_FULL_STACK);
    const railHeight = Math.max(0, Math.min(stack, railLimit));
    // The full stack fits exactly when the budget holds it: only then Help
    // stays on the rail instead of folding into the overflow menu.
    const duoRailFitsHelp = railLimit >= DUO_FULL_STACK;
    return {
      device,
      vertical: true,
      topBar: null,
      banner,
      bottomBand: { x: safe.left, y: h - safe.bottom, width: 0, height: 0 },
      keyboardButton: null,
      keyboardInTopBar: false,
      clipboardButton: null,
      keysStrip,
      duoRail: { x: railX, y: railTop, width: DUO_RAIL_WIDTH, height: railHeight },
      duoRailFitsHelp,
      content: {
        x: safe.left,
        y: contentTop,
        width: Math.max(0, creaseLeft - safe.left),
        height: Math.max(
          0,
          (keysStrip === null ? Math.min(h - safe.bottom, h - keyboard) : stripY - CHROME_GAP) -
            contentTop,
        ),
      },
    };
  }

  const topBarHeight = android ? 56 : 52;
  const round = android ? 48 : 44;
  const edgeInset = android ? 12 : 16;
  const cornerBand = h < 480 ? 0 : android ? 56 : 52;
  const keyStripHeight = android ? 48 : 44;
  const topBarY = android ? safe.top : Math.max(safe.top, 24) + 4;
  const topBar: MirrorRect = {
    x: safe.left,
    y: topBarY,
    width: Math.max(0, w - safe.left - safe.right),
    height: topBarHeight,
  };
  const banner: MirrorRect | null =
    bannerHeight > 0
      ? {
          x: safe.left + 12,
          y: topBar.y + topBar.height + BANNER_GAP,
          width: Math.max(0, w - safe.left - safe.right - 24),
          height: bannerHeight,
        }
      : null;
  const topFloor =
    banner === null ? topBar.y + topBar.height + CHROME_GAP : banner.y + banner.height + BANNER_GAP;

  // The lower deck starts under a horizontal hinge; content stays above it.
  const tabletop =
    hinge !== null &&
    hinge.orientation === "horizontal" &&
    (hinge.bent === true || hinge.bent === null);
  const hingeBottom = tabletop
    ? (hinge as MirrorHinge).rect.y + (hinge as MirrorHinge).rect.height + HINGE_CLEARANCE
    : 0;

  const restBandY = h - Math.max(safe.bottom, 8) - cornerBand;
  const bandY = Math.min(restBandY, Math.max(hingeBottom, restBandY));
  const bottomBand: MirrorRect = {
    x: safe.left,
    y: bandY,
    width: Math.max(0, w - safe.left - safe.right),
    height: cornerBand,
  };

  let bottomCeiling: number;
  let keysStrip: MirrorRect | null = null;
  // The strip's pinned hide button is the one keyboard control while it is
  // drawn: the corner button is null so the two never overlap or duplicate.
  let keyboardButton: MirrorRect | null;
  if (keyboard > 0) {
    // The single-row accessory strip docks immediately above the IME; the
    // resting corner button moves into it (never duplicates). When the IME
    // leaves no room below the bar, no strip is invented.
    const stripY = Math.max(hingeBottom, keyboardTop - keyStripHeight);
    if (stripY >= topFloor) {
      keysStrip = {
        x: safe.left,
        y: stripY,
        width: Math.max(0, w - safe.left - safe.right),
        height: keyStripHeight,
      };
      bottomCeiling = stripY - CHROME_GAP;
      keyboardButton = null;
    } else {
      bottomCeiling = Math.max(topFloor, keyboardTop);
      keyboardButton = {
        x: w - safe.right - edgeInset - round * 3 - CHROME_GAP * 2,
        y: topBar.y + (topBarHeight - round) / 2,
        width: round,
        height: round,
      };
    }
  } else if (input.keysOpen === true) {
    // An explicitly opened strip reserves its own band: below 480 pt the
    // corner band is zero, so the strip docks a real 48/44-high rect at the
    // bottom instead of inheriting the zero-height band.
    const docked: MirrorRect =
      cornerBand === 0
        ? {
            x: safe.left,
            y: h - Math.max(safe.bottom, 8) - keyStripHeight,
            width: Math.max(0, w - safe.left - safe.right),
            height: keyStripHeight,
          }
        : bottomBand;
    if (docked.y >= topFloor) {
      keysStrip = docked;
      bottomCeiling = docked.y - CHROME_GAP;
    } else {
      // No room for the strip: the resting toggle stays the one control.
      bottomCeiling = cornerBand === 0 ? h - safe.bottom : bottomBand.y - CHROME_GAP;
    }
    keyboardButton = null;
  } else {
    bottomCeiling = cornerBand === 0 ? h - safe.bottom : bottomBand.y - CHROME_GAP;
    // Ultra-short landscape folds the button into the top bar's right group.
    keyboardButton =
      cornerBand === 0
        ? {
            // Immediately left of `?`, which sits left of `⋯`.
            x: w - safe.right - edgeInset - round * 3 - CHROME_GAP * 2,
            y: topBar.y + (topBarHeight - round) / 2,
            width: round,
            height: round,
          }
        : {
            x: w - safe.right - edgeInset - round,
            y: bottomBand.y + (bottomBand.height - round) / 2,
            width: round,
            height: round,
          };
  }

  const contentBottom = tabletop
    ? Math.min(bottomCeiling, (hinge as MirrorHinge).rect.y - HINGE_CLEARANCE)
    : bottomCeiling;
  return {
    device,
    vertical: false,
    topBar,
    banner,
    bottomBand,
    keyboardButton,
    // In ultra-short landscape the resting toggle folds into the top bar —
    // but never while the strip is drawn: its pinned hide is the one control.
    keyboardInTopBar: cornerBand === 0 && keysStrip === null,
    clipboardButton: null,
    keysStrip,
    duoRail: null,
    duoRailFitsHelp: false,
    content: {
      x: safe.left,
      y: topFloor,
      width: Math.max(0, w - safe.left - safe.right),
      height: Math.max(0, contentBottom - topFloor),
    },
  };
}
