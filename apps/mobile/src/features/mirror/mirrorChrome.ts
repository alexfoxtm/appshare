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
  DUO_RAIL_GAP,
  DUO_RAIL_HIT_SLOP,
  resolveDuoRailForOwner,
  type DuoRailLayout,
  type DuoRailRegion,
} from "../../lib/duoRail.ts";

/** The chrome classes the spec resolves from platform + hinge + form. */
export type MirrorChromeDevice = "galaxy" | "ipad" | "iphone" | "duo";

/** Local insets in points: the owner's safe area, or the native right bar's limits. */
export type MirrorInsets = {
  readonly top: number;
  readonly bottom: number;
  readonly left: number;
  readonly right: number;
};

/**
 * The stage-local native metrics the shared rail resolver reads. Their bounds
 * are checked against the chrome window before use: a frame from another host
 * size is stale and is ignored.
 */
export type MirrorRailMetrics = {
  readonly width: number;
  readonly height: number;
  readonly safeArea: MirrorInsets;
  readonly rightBarInsets?: MirrorInsets;
  readonly reservedRegions?: ReadonlyArray<DuoRailRegion>;
};

export type MirrorChromeInput = {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: MirrorInsets;
  /**
   * The stage observer's local metrics, when it has reported: safe area,
   * optional native right-bar insets (same shape as the safe area) and active
   * reserved frames. Absent until the first report; stale bounds are ignored.
   */
  readonly metrics?: MirrorRailMetrics | null;
  /** Pinned footer target size when the rail draws a Keyboard item. */
  readonly footerSize?: number;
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
   * The Duo's edge rail: a flush, full-height panel on the right edge, or null
   * elsewhere. It covers the right safe inset so no gap shows beside it.
   */
  readonly duoRail: MirrorRect | null;
  /**
   * The rail's control viewport inside the panel: from the confirmed top
   * (safe area, native bar limit or obstruction) to the confirmed bottom
   * (safe floor, bar limit or IME). Null off the Duo.
   */
  readonly duoRailItems: MirrorRect | null;
  /**
   * The shared resolution the rail draws from: panel, axis, viewport,
   * scroller, first and footer frames. Null off the Duo.
   */
  readonly duoRailLayout: DuoRailLayout | null;
  /** The mirror picture slot: the remainder after every reserved band. */
  readonly content: MirrorRect;
};

const HINGE_CLEARANCE = 8;
const CHROME_GAP = 4;
const BANNER_GAP = 8;
const GALAXY_TARGET = 48;
const GALAXY_INSET = 12;

// The spacer adds one gap, so each button costs its width plus one gap.
export function galaxyTopBarSlots(width: number): number {
  return Math.floor((width - 2 * GALAXY_INSET) / (GALAXY_TARGET + CHROME_GAP));
}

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
    // One resolution for the panel, the control viewport, the content
    // reservation and the anchor frames: the shared Duo rail geometry, fed
    // with this stage's own metrics. A frame whose bounds are not this window
    // is stale and is ignored.
    const stageMetrics =
      input.metrics !== null &&
      input.metrics !== undefined &&
      Math.abs(input.metrics.width - w) <= 0.5 &&
      Math.abs(input.metrics.height - h) <= 0.5
        ? input.metrics
        : null;
    // The same owner resolution as every other Duo screen: this presentation's
    // bounds and safe area, with the native limits observed inside it.
    const rail = resolveDuoRailForOwner({
      metrics: stageMetrics,
      insets: stageMetrics?.safeArea ?? safe,
      owner: { width: w, height: h },
      ...(keyboard > 0 ? { keyboardTop: h - keyboard } : {}),
      targetSize: DUO_RAIL_BUTTON_SIZE,
      ...(input.footerSize !== undefined ? { footerSize: input.footerSize } : {}),
      gap: DUO_RAIL_GAP,
    });
    // Everything left of the rail is the picture's: no top bar, no corner
    // buttons and no half-screen fit around the crease. The panel draws its
    // own hairline, so the picture runs right up to it.
    const contentRight = rail.contentRight;
    // A horizontal crease is the laptop posture on the Duo too: the picture
    // keeps to the upper pane, exactly like the horizontal grammar. The stage
    // passes the hinge only while the split is on (or the crease is bent), so
    // with the split off there is no cap and one picture spans the fold.
    const hingeTop =
      hinge !== null &&
      hinge.orientation === "horizontal" &&
      (hinge.bent === true || hinge.bent === null)
        ? hinge.rect.y - HINGE_CLEARANCE
        : null;
    // The Duo gets the same single-row key strip; it reserves its height
    // from the picture exactly like the horizontal grammar, and stops at the
    // rail so the rail stays one clear column.
    const keyStripHeight = android ? 48 : 44;
    let keysStrip: MirrorRect | null = null;
    let contentBottom = Math.min(
      h - safe.bottom,
      h - keyboard,
      hingeTop ?? Number.POSITIVE_INFINITY,
    );
    // Keyboard stays on the rail if the strip would crowd out the compact
    // notice and the last usable row of the picture.
    const compactNotice = 24;
    const minimumPicture = 44;
    const stripClearance =
      bannerHeight > 0 ? 2 * BANNER_GAP + compactNotice + minimumPicture + CHROME_GAP : 0;
    if (keyboard > 0) {
      const stripY = keyboardTop - keyStripHeight;
      if (stripY >= safe.top + stripClearance) {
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
    const room = Math.max(0, contentBottom - safe.top - 2 * BANNER_GAP);
    const bannerBand =
      keyboard > 0 && bannerHeight + minimumPicture > room
        ? Math.min(bannerHeight, compactNotice, room)
        : bannerHeight;
    const banner: MirrorRect | null =
      bannerBand > 0
        ? {
            x: safe.left + 12,
            y: safe.top + BANNER_GAP,
            width: Math.max(0, contentRight - safe.left - 24),
            height: bannerBand,
          }
        : null;
    const contentTop = banner === null ? safe.top : banner.y + banner.height + BANNER_GAP;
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
      duoRail: rail.panel,
      duoRailItems: rail.viewport,
      duoRailLayout: rail,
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
  const round = android ? GALAXY_TARGET : 44;
  const edgeInset = android ? GALAXY_INSET : 16;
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
  // A keyboard-up layout keeps a usable picture before it keeps a long notice:
  // the floor is the platform's minimum row (48 dp Android, 44 pt iPad). The
  // notice's intrinsic height stays with the caller; only its band is capped.
  const pictureFloor = keyboard > 0 && !iphone ? (android ? 48 : 44) : 0;
  const bannerTop = topBar.y + topBar.height + BANNER_GAP;
  let bannerBand = bannerHeight;
  if (pictureFloor > 0 && bannerHeight > 0) {
    const room = Math.max(0, keyboardTop - bannerTop - BANNER_GAP);
    // Leave the picture floor first; a compact notice action (24 pt visual,
    // 44 pt hit slop) may claim at most the remainder when the floor is not
    // feasible. The text scrolls inside whatever band is left.
    const pictureFirst = Math.max(0, room - pictureFloor);
    bannerBand = Math.min(bannerHeight, Math.min(room, Math.max(pictureFirst, 24)));
  }
  const banner: MirrorRect | null =
    bannerBand > 0
      ? {
          x: safe.left + 12,
          y: bannerTop,
          width: Math.max(0, available - 24),
          height: bannerBand,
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
    const stripY = keyboardTop - keyStripHeight;
    const stripTop = stripY - CHROME_GAP;
    if (stripY >= Math.max(topFloor, hingeBottom) && stripTop - topFloor >= pictureFloor) {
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
  } else if (android) {
    help = available >= 360;
    // Keep Disconnect, Display, More and any top-bar Keyboard ahead of Input.
    inputMode = galaxyTopBarSlots(available) >= (keyboardInTopBar ? 5 : 4);
  } else {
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
    duoRailLayout: null,
    content: {
      x: safe.left,
      y: topFloor,
      width: Math.max(0, available),
      height: Math.max(0, contentBottom - topFloor),
    },
  };
}

/**
 * The chrome input at rest: the IME, the key accessory and a notice are
 * temporary bands that come and go, so they are never part of the size a
 * "Match this device" virtual display is created with.
 */
export function restingChromeInput(input: MirrorChromeInput): MirrorChromeInput {
  return { ...input, keyboardReservedHeight: 0, keysOpen: false, bannerHeight: 0 };
}

/**
 * The picture slot a "Match this device" request asks the Mac for: the
 * resting chrome's picture, or the whole window when the resting layout draws
 * the picture there (the floating Duo toolbar, the Android overlay grammar).
 * The live slot still bounds input; only the virtual display request uses
 * this, so a keyboard that comes and goes never reshapes the display.
 */
export function deriveMatchRequestRect(
  chrome: MirrorChrome,
  window: { readonly width: number; readonly height: number },
  options: { readonly floating?: boolean; readonly overlay?: boolean } = {},
): MirrorRect {
  if (options.floating === true || options.overlay === true) {
    return {
      x: 0,
      y: 0,
      width: clampNonNegative(window.width),
      height: clampNonNegative(window.height),
    };
  }
  return chrome.content;
}

/**
 * The size a Match request can carry, or null when it has none: the native
 * composer then falls back to the live pane, the same rule as a missing prop.
 */
export function matchRequestSize(
  rect: MirrorRect,
): { readonly width: number; readonly height: number } | null {
  if (
    !Number.isFinite(rect.width) ||
    !Number.isFinite(rect.height) ||
    rect.width <= 0 ||
    rect.height <= 0
  ) {
    return null;
  }
  return { width: rect.width, height: rect.height };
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
 * The horizontal center the resolver confirmed for the rail's targets. It is
 * the band axis only while the native right bar allows the whole hit lane;
 * when the bar excludes part of the band, `first` is clamped left of it.
 */
export function duoRailTargetCenter(layout: Pick<DuoRailLayout, "first">): number {
  return layout.first.x + layout.first.width / 2;
}

/**
 * The Duo rail's control rects as drawn: Display, Direct Touch, Help, More
 * under Disconnect, Keyboard pinned at the foot. Anchors come from the shared
 * resolution's confirmed frames (`first`, `footer`) and scroller, move with
 * the column's `scroll`, and stay inside its scroller.
 */
export function duoRailSlots(
  layout: Pick<DuoRailLayout, "first" | "footer" | "scroller">,
  options: { readonly inputMode: boolean; readonly help: boolean; readonly keyboard: boolean },
  scroll = 0,
): MirrorDuoRailSlots {
  const step = DUO_RAIL_BUTTON_SIZE + DUO_RAIL_GAP;
  // Across the overlaid 1 pt divider: one gap on each side, no extra height.
  const groupStep = step + DUO_RAIL_GAP;
  const offset = Math.max(0, Number.isFinite(scroll) ? scroll : 0);
  const top = layout.scroller.y + DUO_RAIL_HIT_SLOP;
  const bottom = Math.max(
    top,
    layout.scroller.y + layout.scroller.height - DUO_RAIL_HIT_SLOP - DUO_RAIL_BUTTON_SIZE,
  );
  const slot = (y: number): MirrorRect => ({
    x: duoRailTargetCenter(layout) - DUO_RAIL_BUTTON_SIZE / 2,
    y: Math.max(top, Math.min(y - offset, bottom)),
    width: DUO_RAIL_BUTTON_SIZE,
    height: DUO_RAIL_BUTTON_SIZE,
  });
  // Disconnect is `first`; Display follows the divider, then 48 pt steps.
  let y = layout.first.y + groupStep;
  const display = slot(y);
  y += step;
  const inputMode = options.inputMode ? slot(y) : null;
  if (inputMode !== null) y += step;
  const help = options.help ? slot(y) : null;
  if (help !== null) y += step;
  const overflow = slot(y);
  const keyboard = options.keyboard ? layout.footer : null;
  return { display, inputMode, help, overflow, keyboard };
}

/** The column height the Duo rail needs to show every item without scrolling. */
export function duoRailStackHeight(options: {
  readonly inputMode: boolean;
  readonly help: boolean;
  readonly keyboard: boolean;
}): number {
  // One button per item; the divider overlays a gap and consumes no height.
  const buttons = 3 + (options.inputMode ? 1 : 0) + (options.help ? 1 : 0);
  const top = buttons * DUO_RAIL_BUTTON_SIZE + buttons * DUO_RAIL_GAP;
  return options.keyboard ? top + DUO_RAIL_GAP + DUO_RAIL_GAP + DUO_RAIL_BUTTON_SIZE : top;
}
