/**
 * Pure chrome geometry for the Mirror route (rail spec §3): reserved bands
 * first, the mirror picture strictly inside what remains. Galaxy (Android)
 * and iPad get the top bar plus corner buttons; the iPhone Duo gets the right
 * rail in every posture, with every control in it, and the picture takes all
 * the rest of the screen. No device names are read.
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
   * The native layout reports this iPhone as a Duo (it has a hinge). The Duo
   * keeps its rail chrome whether the crease is vertical, horizontal or not
   * reported, so its controls never fall back to the top bar and corners.
   */
  readonly duo?: boolean;
  /**
   * The height the lift still occupies: raised on willShow, held through a
   * shrink or hide, lowered only on didShow/didHide (useMirrorKeyboard).
   */
  readonly keyboardReservedHeight: number;
  /** The measured notice/error banner height; 0 when none is drawn. */
  readonly bannerHeight?: number;
  /** The measured Duo rail stack height (nominal 274 for 5 buttons + 2 dividers). */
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
  /** The mirror picture slot: the remainder after every reserved band. */
  readonly content: MirrorRect;
};

const HINGE_CLEARANCE = 8;
const CHROME_GAP = 4;
const BANNER_GAP = 8;
const DUO_STATUS_PILL_ROW = 32;
const DUO_RAIL_WIDTH = 56;

function clampNonNegative(value: number): number {
  return Number.isFinite(value) ? Math.max(0, value) : 0;
}

/** The spec's device classes: Android is always the Galaxy chrome. */
export function mirrorChromeDevice(input: {
  readonly platform: "ios" | "android";
  readonly hinge: MirrorHinge | null;
  readonly duo?: boolean;
}): MirrorChromeDevice {
  if (input.platform === "android") return "galaxy";
  return input.duo === true || input.hinge?.orientation === "vertical" ? "duo" : "ipad";
}

/**
 * The reserved bands and the picture slot: top bar, banner under it, bottom
 * reservation (IME accessory row, keys strip or corner band), tabletop hinge,
 * then what is left. The Duo reserves only the right rail and the key strip:
 * the picture fills everything else, across the crease, so the Mac screen
 * runs full height and full width up to the rail.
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
    const railX = Math.max(safe.left, w - safe.right - 8 - DUO_RAIL_WIDTH);
    const railTop = safe.top + DUO_STATUS_PILL_ROW + 8;
    const railLimit = Math.min(h - safe.bottom, h - keyboard) - 8 - railTop;
    const stack = clampNonNegative(input.railStackHeight ?? 274);
    const railHeight = Math.max(0, Math.min(stack, railLimit));
    // Everything left of the rail is the picture's: no top bar, no corner
    // buttons and no half-screen fit around the crease.
    const contentRight = Math.max(safe.left, railX - CHROME_GAP);
    const banner: MirrorRect | null =
      bannerHeight > 0
        ? {
            x: safe.left + 12,
            y: safe.top + 8,
            width: Math.max(0, contentRight - safe.left - 24),
            height: bannerHeight,
          }
        : null;
    const contentTop = banner === null ? safe.top : banner.y + banner.height + BANNER_GAP;
    // The Duo gets the same single-row key strip; it reserves its height
    // from the picture exactly like the horizontal grammar, and stops at the
    // rail so the rail stays one clear column.
    const keyStripHeight = android ? 48 : 44;
    let keysStrip: MirrorRect | null = null;
    let contentBottom = Math.min(h - safe.bottom, h - keyboard);
    if (keyboard > 0) {
      const stripY = keyboardTop - keyStripHeight;
      if (stripY >= safe.top) {
        keysStrip = {
          x: safe.left,
          y: stripY,
          width: Math.max(0, contentRight - safe.left),
          height: keyStripHeight,
        };
        contentBottom = Math.min(contentBottom, stripY - CHROME_GAP);
      }
    } else if (input.keysOpen === true) {
      const stripY = h - Math.max(safe.bottom, 8) - keyStripHeight;
      keysStrip = {
        x: safe.left,
        y: stripY,
        width: Math.max(0, contentRight - safe.left),
        height: keyStripHeight,
      };
      contentBottom = Math.min(contentBottom, stripY - CHROME_GAP);
    }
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
      content: {
        x: safe.left,
        y: contentTop,
        width: Math.max(0, contentRight - safe.left),
        height: Math.max(0, contentBottom - contentTop),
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
      // The strip's pinned hide button is the one Hide action: no corner
      // Keyboard is drawn beside it.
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
    keysStrip = bottomBand;
    bottomCeiling = bottomBand.y - CHROME_GAP;
    // The strip's pinned close button owns the action.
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
    keyboardInTopBar: cornerBand === 0,
    clipboardButton: null,
    keysStrip,
    duoRail: null,
    content: {
      x: safe.left,
      y: topFloor,
      width: Math.max(0, w - safe.left - safe.right),
      height: Math.max(0, contentBottom - topFloor),
    },
  };
}
