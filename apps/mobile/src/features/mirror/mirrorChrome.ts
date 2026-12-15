/**
 * Pure chrome geometry for the Mirror route (rail spec §3): reserved bands
 * first, the mirror picture strictly inside what remains. Galaxy (Android),
 * iPad and the ordinary iPhone get the top bar plus corner buttons; the
 * iPhone Duo gets the right rail in every posture, with every control in it,
 * and the picture takes all the rest of the screen. The iPhone's horizontal
 * grammar is the Neon one in both orientations, sized from its real insets.
 * No device names are read.
 */

import type { MirrorHinge, MirrorRect } from "./mirrorLayout.ts";
import {
  DUO_RAIL_BUTTON_SIZE,
  DUO_RAIL_COLUMN_WIDTH,
  DUO_RAIL_DIVIDER_HEIGHT,
  DUO_RAIL_GAP,
  duoRailColumnX,
  duoRailItemsBottom,
  duoRailItemsTop,
} from "../../lib/duoRail.ts";

/** The chrome classes the spec resolves from platform + hinge + form. */
export type MirrorChromeDevice = "galaxy" | "ipad" | "iphone" | "duo";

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
   * This iOS window is an ordinary iPhone (not an iPad, not a Duo). It uses
   * the horizontal Neon grammar in both orientations, with the bar 4 pt under
   * the real safe top. Defaults to false so existing callers keep the iPad.
   */
  readonly iphone?: boolean;
  /**
   * The height the lift still occupies: raised on willShow, held through a
   * shrink or hide, lowered only on didShow/didHide (useMirrorKeyboard).
   */
  readonly keyboardReservedHeight: number;
  /** The measured notice/error banner height; 0 when none is drawn. */
  readonly bannerHeight?: number;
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
  /** True when the top bar owns the keyboard button (never beside a key strip). */
  readonly keyboardInTopBar: boolean;
  /** The top bar draws Help; false folds it into More. */
  readonly topBarHelp: boolean;
  /** The top bar draws the Input switch; false folds it into the menu. */
  readonly topBarInput: boolean;
  /**
   * The round clipboard button in the bottom-left corner. Null until the
   * native clipboard-send capability exists: no fake or dead button.
   */
  readonly clipboardButton: MirrorRect | null;
  /** The single-row key accessory strip, or null when it is not drawn. */
  readonly keysStrip: MirrorRect | null;
  /**
   * The Duo's edge rail: a flush, full-height panel on the right edge (top
   * of the window down to the bottom, or to the top of the IME), or null
   * elsewhere. It covers the right safe inset so no gap shows beside it.
   */
  readonly duoRail: MirrorRect | null;
  /**
   * The rail's 56 pt button column inside the panel: under the status pill
   * row, down to the bottom safe edge or the IME. Null off the Duo.
   */
  readonly duoRailItems: MirrorRect | null;
  /** The mirror picture slot: the remainder after every reserved band. */
  readonly content: MirrorRect;
};

const HINGE_CLEARANCE = 8;
const CHROME_GAP = 4;
const BANNER_GAP = 8;

function clampNonNegative(value: number): number {
  return Number.isFinite(value) ? Math.max(0, value) : 0;
}

/** The spec's device classes: Android is always the Galaxy chrome. */
export function mirrorChromeDevice(input: {
  readonly platform: "ios" | "android";
  readonly hinge: MirrorHinge | null;
  readonly duo?: boolean;
  readonly iphone?: boolean;
}): MirrorChromeDevice {
  if (input.platform === "android") return "galaxy";
  if (input.duo === true || input.hinge?.orientation === "vertical") return "duo";
  return input.iphone === true ? "iphone" : "ipad";
}

/**
 * The reserved bands and the picture slot: top bar, banner, bottom
 * reservation (IME row, keys strip or corner band), tabletop hinge, then the
 * rest. The Duo reserves only the right rail and the key strip, so the picture
 * fills everything else across the crease.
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
    // The rail is a flush edge panel: no inset from the right edge, no
    // floating pill. Its buttons sit in the 56 pt column left of the right
    // safe inset; the panel itself runs under that inset to the edge.
    const railX = Math.max(safe.left, duoRailColumnX(w, safe.right));
    const railBottom = keyboard > 0 ? Math.max(0, h - keyboard) : h;
    const itemsTop = duoRailItemsTop(safe.top);
    const itemsBottom = duoRailItemsBottom(h, safe.bottom, keyboard);
    // Everything left of the rail is the picture's: no top bar, no corner
    // buttons and no half-screen fit around the crease. The panel draws its
    // own hairline, so the picture runs right up to it.
    const contentRight = railX;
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
      // The rail scrolls its column, so nothing folds there.
      topBarHelp: true,
      topBarInput: true,
      clipboardButton: null,
      keysStrip,
      duoRail: { x: railX, y: 0, width: Math.max(0, w - railX), height: railBottom },
      duoRailItems: {
        x: railX,
        y: itemsTop,
        width: DUO_RAIL_COLUMN_WIDTH,
        height: Math.max(0, itemsBottom - itemsTop),
      },
      content: {
        x: safe.left,
        y: contentTop,
        width: Math.max(0, contentRight - safe.left),
        height: Math.max(0, contentBottom - contentTop),
      },
    };
  }

  const iphone = device === "iphone";
  const topBarHeight = android ? 56 : 52;
  const round = android ? 48 : 44;
  const edgeInset = android ? 12 : 16;
  const cornerBand = h < 480 ? 0 : android ? 56 : 52;
  const keyStripHeight = android ? 48 : 44;
  const available = w - safe.left - safe.right;
  // The iPhone bar sits 4 pt under the real safe top in both orientations:
  // landscape has no Dynamic Island to reserve for. The iPad keeps its 24 pt
  // pill reservation; Android's bar starts at the safe top.
  const topBarY = iphone ? safe.top + 4 : android ? safe.top : Math.max(safe.top, 24) + 4;
  const topBar: MirrorRect = {
    x: safe.left,
    y: topBarY,
    width: Math.max(0, available),
    height: topBarHeight,
  };
  const banner: MirrorRect | null =
    bannerHeight > 0
      ? {
          x: safe.left + 12,
          y: topBar.y + topBar.height + BANNER_GAP,
          width: Math.max(0, available - 24),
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
    width: Math.max(0, available),
    height: cornerBand,
  };

  let bottomCeiling: number;
  let keysStrip: MirrorRect | null = null;
  /** The keyboard button is drawn, and whether the top bar owns it. */
  let keyboardDrawn = true;
  let keyboardInTopBar = false;
  if (keyboard > 0) {
    // The single-row accessory strip docks immediately above the IME; the
    // resting corner button moves into it (never duplicates). When the IME
    // leaves no room below the bar, no strip is invented and the bar owns the
    // one Keyboard button instead.
    const stripY = Math.max(hingeBottom, keyboardTop - keyStripHeight);
    if (stripY >= topFloor) {
      keysStrip = {
        x: safe.left,
        y: stripY,
        width: Math.max(0, available),
        height: keyStripHeight,
      };
      bottomCeiling = stripY - CHROME_GAP;
      // The strip's pinned hide button is the one Hide action.
      keyboardDrawn = false;
    } else {
      bottomCeiling = Math.max(topFloor, keyboardTop);
      keyboardInTopBar = true;
    }
  } else if (input.keysOpen === true) {
    // The resting Keys row takes the corner band. An ultra-short landscape
    // collapses that band, but the person still asked for keys: the row keeps
    // its real platform height at the bottom instead of drawing zero.
    const keysBand =
      bottomBand.height > 0
        ? bottomBand
        : {
            x: bottomBand.x,
            y: h - Math.max(safe.bottom, 8) - keyStripHeight,
            width: bottomBand.width,
            height: keyStripHeight,
          };
    keysStrip = keysBand;
    bottomCeiling = keysBand.y - CHROME_GAP;
    // The strip's pinned close button owns the action.
    keyboardDrawn = false;
  } else {
    bottomCeiling = cornerBand === 0 ? h - safe.bottom : bottomBand.y - CHROME_GAP;
    // Short landscape folds the button into the top bar's right group.
    keyboardInTopBar = cornerBand === 0;
  }

  // The top bar's item slots, counted from the right edge: More owns slot 0,
  // Help 1, Keyboard next and Input last. Folding removes a slot, so the
  // remaining items stay on the same 48 pt (44 + 4) grid as the spec's
  // [W-R-60] More and 16 pt margin.
  const slot = (index: number): MirrorRect => ({
    x: w - safe.right - edgeInset - round - (round + CHROME_GAP) * index,
    y: topBar.y + (topBarHeight - round) / 2,
    width: round,
    height: round,
  });
  let help = true;
  let inputMode = true;
  if (iphone) {
    // Display runs from L+64 to the first right-hand item: what is left is
    // the name's room. Below 120 pt it stops being a display title, so Help
    // folds into More first and Input (into the menu) only after that.
    const displayWidth = (): number =>
      available -
      edgeInset -
      round -
      CHROME_GAP -
      (round + CHROME_GAP) * ((help ? 1 : 0) + (inputMode ? 1 : 0) + (keyboardInTopBar ? 1 : 0)) -
      (edgeInset + round + CHROME_GAP);
    if (available < 360) help = false;
    if (displayWidth() < 120) help = false;
    if (displayWidth() < 120) inputMode = false;
  } else {
    // The iPad and Galaxy keep one 360 pt bar: below it Help lives in More.
    help = w >= 360;
  }
  const keyboardButton: MirrorRect | null = !keyboardDrawn
    ? null
    : keyboardInTopBar
      ? slot(1 + (help ? 1 : 0))
      : {
          x: w - safe.right - edgeInset - round,
          y: bottomBand.y + (bottomBand.height - round) / 2,
          width: round,
          height: round,
        };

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
    keyboardInTopBar,
    topBarHelp: help,
    topBarInput: inputMode,
    clipboardButton: null,
    keysStrip,
    duoRail: null,
    duoRailItems: null,
    content: {
      x: safe.left,
      y: topFloor,
      width: Math.max(0, available),
      height: Math.max(0, contentBottom - topFloor),
    },
  };
}

/** Where each Duo rail control sits, for anchoring its menu or card. */
export type MirrorDuoRailSlots = {
  readonly display: MirrorRect;
  readonly inputMode: MirrorRect | null;
  readonly help: MirrorRect | null;
  readonly overflow: MirrorRect;
  readonly keyboard: MirrorRect | null;
};

/**
 * The Duo rail's control rects as drawn: Display, Direct Touch, Help, More
 * under Disconnect, Keyboard pinned at the foot. Upper rects move with the
 * column's `scroll` and stay inside it, so menus anchor to visible buttons.
 */
export function duoRailSlots(
  items: MirrorRect,
  options: { readonly inputMode: boolean; readonly help: boolean; readonly keyboard: boolean },
  scroll = 0,
): MirrorDuoRailSlots {
  const step = DUO_RAIL_BUTTON_SIZE + DUO_RAIL_GAP;
  const keyboard = options.keyboard
    ? {
        x: items.x + (items.width - DUO_RAIL_BUTTON_SIZE) / 2,
        y: items.y + items.height - DUO_RAIL_BUTTON_SIZE,
        width: DUO_RAIL_BUTTON_SIZE,
        height: DUO_RAIL_BUTTON_SIZE,
      }
    : null;
  // The upper column ends above the pinned group's gap and divider.
  const upperBottom =
    keyboard !== null
      ? keyboard.y - DUO_RAIL_GAP - DUO_RAIL_DIVIDER_HEIGHT - DUO_RAIL_GAP
      : items.y + items.height;
  const offset = Math.max(0, Number.isFinite(scroll) ? scroll : 0);
  const slot = (y: number): MirrorRect => ({
    x: items.x + (items.width - DUO_RAIL_BUTTON_SIZE) / 2,
    y: Math.max(items.y, Math.min(y - offset, upperBottom - DUO_RAIL_BUTTON_SIZE)),
    width: DUO_RAIL_BUTTON_SIZE,
    height: DUO_RAIL_BUTTON_SIZE,
  });
  // Disconnect, then the 1 pt divider with a gap on each side.
  let y = items.y + step + DUO_RAIL_DIVIDER_HEIGHT + DUO_RAIL_GAP;
  const display = slot(y);
  y += step;
  const inputMode = options.inputMode ? slot(y) : null;
  if (inputMode !== null) y += step;
  const help = options.help ? slot(y) : null;
  if (help !== null) y += step;
  const overflow = slot(y);
  return { display, inputMode, help, overflow, keyboard };
}

/** The column height the Duo rail needs to show every item without scrolling. */
export function duoRailStackHeight(options: {
  readonly inputMode: boolean;
  readonly help: boolean;
  readonly keyboard: boolean;
}): number {
  const buttons = 3 + (options.inputMode ? 1 : 0) + (options.help ? 1 : 0);
  const top = buttons * DUO_RAIL_BUTTON_SIZE + buttons * DUO_RAIL_GAP + DUO_RAIL_DIVIDER_HEIGHT;
  return options.keyboard
    ? top + DUO_RAIL_GAP + DUO_RAIL_DIVIDER_HEIGHT + DUO_RAIL_GAP + DUO_RAIL_BUTTON_SIZE
    : top;
}
