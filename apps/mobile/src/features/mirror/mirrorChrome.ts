/**
 * Pure chrome geometry for the Mirror route (rail spec §3): reserved bands first, the picture
 * strictly inside what remains. Galaxy, iPad and the ordinary iPhone get the top bar plus
 * corner buttons; the iPhone Duo gets the right rail in every posture with every control in
 * it, and the picture takes the rest. The Neon horizontal grammar, from real insets.
 */

import { MIRROR_DOCKED_TOP_PAD } from "./mirrorCapsuleMetrics.ts";
import { resolvedKeyboardTop } from "./mirrorInsets.ts";
import { bookControlsSide, type MirrorHinge, type MirrorRect } from "./mirrorLayout.ts";
import { deriveWindowSizeClass } from "../../lib/window-size-class";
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
  /** This window is on a hinged device (the Duo's inner display or cover). */
  readonly hasHinge?: boolean;
  /**
   * UIKit's width class on iOS, carried with the report. The Galaxy has no
   * such report: it lays out from the Android window size classes.
   */
  readonly horizontalSizeClass?: "compact" | "regular";
  /** The system's vertical navigation bar edge, when it reports one. */
  readonly verticalBarEdge?: MirrorVerticalBarEdge;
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
  /** Keys strip toggled on from the overflow menu while the IME is closed. */
  readonly keysOpen?: boolean;
  /**
   * The chrome tucked away for full screen. Nothing is reserved: the picture
   * takes the window, and the stage keeps only its reveal handle.
   */
  readonly tucked?: boolean;
  /**
   * This iPad is drawn in a window (Slide Over, Split View, Stage Manager)
   * rather than full screen. The system keeps its window buttons at the
   * leading edge, so the session bar starts after them.
   */
  readonly windowed?: boolean;
  /** The session microphone takes a round slot in the horizontal bar. */
  readonly microphone?: boolean;
};

export type MirrorChrome = {
  readonly device: MirrorChromeDevice;
  /** One vertical rail on the Duo, one horizontal grammar everywhere else. */
  readonly vertical: boolean;
  /** The slim horizontal bar, or null on the Duo. */
  readonly topBar: MirrorRect | null;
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
  /**
   * The top bar rect already carries the window's leading and trailing
   * margins, so its row draws no extra horizontal inset. False full screen.
   */
  readonly topBarScoped: boolean;
  /** The Galaxy's two-page plan while its fold is bent; null everywhere else. */
  readonly fold: MirrorGalaxyFold | null;
};

/**
 * A bent Galaxy fold splits the window into two pages, per Samsung's Flex guidance: the
 * stream on one, the controls on the other, nothing on the crease. Flex (a horizontal fold)
 * puts the stream on top; book (a vertical fold) gives the controls the side
 * `bookControlsSide` picks.
 */
export type MirrorGalaxyFold = {
  readonly posture: "flex" | "book";
  /** The stream's page, inside the safe area and clear of the crease. */
  readonly picturePage: MirrorRect;
  /** The page that holds the top bar, the corner button and the key row. */
  readonly controlsPage: MirrorRect;
  /** The glass Fill may reach: the stream's page out to the window edges, never across the crease. */
  readonly glass: MirrorRect;
};

const HINGE_CLEARANCE = 8;
const CHROME_GAP = 4;
const GALAXY_TARGET = 48;
const GALAXY_INSET = 12;
const GALAXY_BAR_HEIGHT = 56;
/** The system's window buttons at the leading edge of a windowed iPad. */
export const WINDOW_BUTTONS_INSET = 64;
/** The session bar's trailing margin inside a window. */
export const WINDOW_TRAILING_MARGIN = 12;
/** The compact row's tighter gap. */
const COMPACT_CHROME_GAP = 2;
/** The display pill's fixed parts: padding, avatar, gaps and chevron. */
export const MIRROR_BAR_PILL_FIXED = 2 * 8 + 28 + 2 * 6 + 12;
/**
 * The name-less compact pill as drawn: px-1.5 padding, the 24 pt avatar, one
 * gap-1 slot (the name is not mounted) and the 12 pt chevron. It is wider than
 * the 44 pt target, so the row must measure this, not the hit target.
 */
export const MIRROR_BAR_COMPACT_PILL = 2 * 6 + 24 + 4 + 12;
/** The narrowest display name worth drawing. */
export const MIRROR_BAR_NAME_MIN = 64;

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

/** Where the system reports its vertical navigation bar, if anywhere. */
export type MirrorVerticalBarEdge = "none" | "left" | "right";

/**
 * The Duo hinge as the bar decision reads it: open (fully or partly), flat
 * (folded shut), or not known yet.
 */
export type MirrorHingeOpening = "open" | "flat" | "unknown";

/** Which grammar draws the session controls: the top strip or the side bar. */
export type MirrorBarPlacement = "topStrip" | "verticalBar";

/**
 * Where the Mirror session controls go: the side bar only when the system
 * reports a vertical bar edge, the Duo hinge is open and the surface is
 * sideways; every other form keeps the horizontal top strip.
 */
export function mirrorBarPlacement(input: {
  readonly verticalBarEdge: MirrorVerticalBarEdge;
  readonly hinge: MirrorHingeOpening;
  readonly surface: { readonly width: number; readonly height: number };
}): MirrorBarPlacement {
  const sideways = input.surface.width > input.surface.height;
  return input.verticalBarEdge !== "none" && input.hinge === "open" && sideways
    ? "verticalBar"
    : "topStrip";
}

/**
 * Folds the stage's hinge signals into open, flat or unknown: an active
 * division is open, a reported angle can only make it flat, and an inner
 * display with a side bar is open flat while the cover is flat.
 */
export function mirrorHingeOpening(input: {
  readonly hinge: MirrorHinge | null;
  readonly hasHinge: boolean;
  readonly verticalBarEdge?: MirrorVerticalBarEdge;
}): MirrorHingeOpening {
  if (input.hinge !== null) return input.hinge.bent === false ? "flat" : "open";
  if (!input.hasHinge) return "unknown";
  return (input.verticalBarEdge ?? "none") === "none" ? "flat" : "open";
}

/**
 * The session bar's leading and trailing edges. A full-screen iPad (and every
 * other form) uses the safe area; a window adds the system window buttons on
 * the leading edge only and keeps a 12 pt trailing margin.
 */
export function mirrorTopBarInsets(input: {
  readonly windowed: boolean;
  readonly safeArea: MirrorInsets;
}): { readonly leading: number; readonly trailing: number } {
  return input.windowed
    ? {
        leading: input.safeArea.left + WINDOW_BUTTONS_INSET,
        trailing: input.safeArea.right + WINDOW_TRAILING_MARGIN,
      }
    : { leading: input.safeArea.left, trailing: input.safeArea.right };
}

export type MirrorTopBarFit = {
  readonly nameRoom: number;
  readonly nameVisible: boolean;
  /** The regular row does not fit: the pill drops its name and tightens. */
  readonly compact: boolean;
};

/**
 * The room the display name keeps in the horizontal bar, measured from the bar
 * itself: inner width after edge insets, minus every round target beside the
 * pill (each costs its target and one gap) and the pill's fixed parts. When the
 * name cannot keep its minimum, the pill switches to compact metrics.
 */
export function mirrorTopBarFit(options: {
  readonly width: number;
  readonly roundTargets: number;
  readonly round: number;
  readonly inset: number;
  readonly pillFixed: number;
  readonly gap: number;
  readonly nameMin: number;
}): MirrorTopBarFit {
  const { width, roundTargets, round, inset, pillFixed, gap, nameMin } = options;
  const nameRoom = Math.max(
    0,
    width - 2 * inset - roundTargets * round - pillFixed - (roundTargets + 1) * gap,
  );
  return { nameRoom, nameVisible: nameRoom >= nameMin, compact: nameRoom < nameMin };
}

export type MirrorTopBarRow = {
  readonly compact: boolean;
  readonly nameVisible: boolean;
  /** Input is drawn; false folds it into More. */
  readonly input: boolean;
  /** The row's drawn width at the metrics it chose. */
  readonly width: number;
};

/**
 * The row the top bar draws. The regular metrics keep the name; when it no
 * longer fits, the compact row tightens the gap and drops the name, but its
 * pill is still the drawn 52 pt. If that row is wider than the bar, Input
 * folds into More before Keyboard gives up its slot.
 */
export function mirrorTopBarRow(options: {
  readonly width: number;
  readonly inset: number;
  readonly round: number;
  readonly gap: number;
  readonly pillFixed: number;
  readonly nameMin: number;
  readonly microphone: boolean;
  readonly input: boolean;
  readonly keyboard: boolean;
  readonly help: boolean;
}): MirrorTopBarRow {
  const roundTargets = (input: boolean): number =>
    1 +
    (options.microphone ? 1 : 0) +
    (input ? 1 : 0) +
    (options.keyboard ? 1 : 0) +
    (options.help ? 1 : 0) +
    1;
  const fit = (input: boolean) =>
    mirrorTopBarFit({
      width: options.width,
      roundTargets: roundTargets(input),
      round: options.round,
      inset: options.inset,
      pillFixed: options.pillFixed,
      gap: options.gap,
      nameMin: options.nameMin,
    });
  const regular = fit(options.input);
  if (!regular.compact) {
    const targets = roundTargets(options.input);
    return {
      compact: false,
      nameVisible: regular.nameVisible,
      input: options.input,
      width:
        2 * options.inset +
        targets * options.round +
        options.pillFixed +
        (targets + 1) * options.gap,
    };
  }
  const compactWidth = (input: boolean): number => {
    const targets = roundTargets(input);
    return (
      2 * options.inset +
      targets * options.round +
      MIRROR_BAR_COMPACT_PILL +
      (targets + 1) * COMPACT_CHROME_GAP
    );
  };
  // Keep Input only when the compact row with it already fits.
  const input = options.input && compactWidth(true) <= options.width;
  return {
    compact: true,
    nameVisible: false,
    input,
    width: compactWidth(input),
  };
}

/**
 * The reserved bands and the picture slot: top bar, bottom reservation (IME
 * row, keys strip or corner band), tabletop hinge, then the rest. The Duo
 * reserves only the right rail and the key strip, so the picture fills
 * everything else across the crease.
 */
export function deriveMirrorChrome(input: MirrorChromeInput): MirrorChrome {
  const { window: size, safeArea: safe, hinge } = input;
  const w = clampNonNegative(size.width);
  const h = clampNonNegative(size.height);
  const device = mirrorChromeDevice(input);
  if (input.tucked === true) {
    // Full screen: no band, rail or strip is reserved, so the picture is the
    // whole window and the stage draws only its reveal handle over it.
    return {
      device,
      vertical: false,
      topBar: null,
      bottomBand: { x: 0, y: h, width: 0, height: 0 },
      keyboardButton: null,
      keyboardInTopBar: false,
      topBarHelp: false,
      topBarInput: false,
      clipboardButton: null,
      keysStrip: null,
      duoRail: null,
      duoRailItems: null,
      duoRailLayout: null,
      content: { x: 0, y: 0, width: w, height: h },
      topBarScoped: false,
      fold: null,
    };
  }
  const android = input.platform === "android";
  const sizeClass = deriveWindowSizeClass({ width: w, height: h });
  const keyboard = clampNonNegative(input.keyboardReservedHeight);
  const keyboardTop = resolvedKeyboardTop({
    windowHeight: h,
    safeArea: safe,
    keyboardHeight: keyboard,
  });
  // The Duo's controls live in the side bar only while the system has one, the
  // hinge is open and the surface is sideways. Every other form keeps the
  // horizontal strip, so the Duo reads exactly like the phone or tablet it is
  // being held as.
  const verticalBarEdge = input.metrics?.verticalBarEdge ?? "none";
  const barPlacement = mirrorBarPlacement({
    verticalBarEdge,
    hinge: mirrorHingeOpening({
      hinge,
      hasHinge: input.duo === true || input.metrics?.hasHinge === true,
      verticalBarEdge,
    }),
    surface: { width: w, height: h },
  });

  if (device === "duo" && barPlacement === "verticalBar") {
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
      // The column follows the system's reported bar edge, left or right.
      edge: verticalBarEdge === "left" ? "left" : "right",
      ...(keyboard > 0
        ? {
            keyboardTop: resolvedKeyboardTop({
              windowHeight: h,
              safeArea: safe,
              keyboardHeight: keyboard,
            }),
          }
        : {}),
      targetSize: DUO_RAIL_BUTTON_SIZE,
      ...(input.footerSize !== undefined ? { footerSize: input.footerSize } : {}),
      gap: DUO_RAIL_GAP,
    });
    // Everything beside the rail is the picture's: no top bar, no corner
    // buttons and no half-screen fit around the crease. The panel draws its
    // own hairline, so the picture runs right up to it.
    const contentLeft = Math.max(rail.contentLeft, safe.left);
    const contentRight = Math.min(rail.contentRight, w - safe.right);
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
      resolvedKeyboardTop({ windowHeight: h, safeArea: safe, keyboardHeight: keyboard }),
      hingeTop ?? Number.POSITIVE_INFINITY,
    );
    // Keyboard stays on the rail only when the strip clears the safe top.
    if (keyboard > 0) {
      const stripY = keyboardTop - keyStripHeight;
      if (stripY >= safe.top) {
        keysStrip = {
          x: contentLeft,
          y: stripY,
          width: Math.max(0, contentRight - contentLeft),
          height: keyStripHeight,
        };
        contentBottom = Math.min(contentBottom, stripY - CHROME_GAP);
      }
    } else if (input.keysOpen === true) {
      const stripY = h - Math.max(safe.bottom, 8) - keyStripHeight;
      keysStrip = {
        x: contentLeft,
        y: stripY,
        width: Math.max(0, contentRight - contentLeft),
        height: keyStripHeight,
      };
      contentBottom = Math.min(contentBottom, stripY - CHROME_GAP);
    }
    const contentTop = safe.top;
    return {
      device,
      vertical: true,
      topBar: null,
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
        x: contentLeft,
        y: contentTop,
        width: Math.max(0, contentRight - contentLeft),
        height: Math.max(0, contentBottom - contentTop),
      },
      topBarScoped: false,
      fold: null,
    };
  }

  if (android && hinge !== null && hinge.bent === true) {
    const fold = deriveGalaxyFoldChrome(input, hinge, w, h);
    if (fold !== null) return fold;
  }

  const iphone = device === "iphone";
  const topBarHeight = android ? GALAXY_BAR_HEIGHT : 52;
  const round = android ? GALAXY_TARGET : 44;
  const edgeInset = android ? GALAXY_INSET : 16;
  // A compact-height window has no room for the resting corner band.
  const cornerBand = sizeClass.height === "compact" ? 0 : android ? 56 : 52;
  const keyStripHeight = android ? 48 : 44;
  const available = w - safe.left - safe.right;
  // A windowed iPad keeps the system's window buttons clear on the leading
  // edge and a 12 pt trailing margin; full screen keeps the plain safe area.
  const windowedBar = device === "ipad" && input.windowed === true;
  const bar = mirrorTopBarInsets({ windowed: windowedBar, safeArea: safe });
  const barWidth = Math.max(0, w - bar.leading - bar.trailing);
  // The iPhone bar sits 4 pt under the real safe top in both orientations:
  // landscape has no Dynamic Island to reserve for. The iPad keeps its 24 pt
  // pill reservation; Android's bar starts at the safe top.
  const topBarY = iphone ? safe.top + 4 : android ? safe.top : Math.max(safe.top, 24) + 4;
  const topBar: MirrorRect = {
    x: bar.leading,
    y: topBarY,
    width: barWidth,
    height: topBarHeight,
  };
  // The platform's minimum row for the picture when the keyboard is up
  // (48 dp Android, 44 pt iPad).
  const pictureFloor = keyboard > 0 && !iphone ? (android ? 48 : 44) : 0;
  const topFloor = topBar.y + topBar.height + CHROME_GAP;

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
    x: w - bar.trailing - edgeInset - round - (round + CHROME_GAP) * index,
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
    // The regular row may already have dropped the name: measure the compact
    // row too, and fold Input into More when even that is wider than the bar.
    const row = mirrorTopBarRow({
      width: barWidth,
      // A scoped rect already carries the window's margins.
      inset: windowedBar ? 0 : edgeInset,
      round,
      gap: CHROME_GAP,
      pillFixed: MIRROR_BAR_PILL_FIXED,
      nameMin: MIRROR_BAR_NAME_MIN,
      microphone: input.microphone === true,
      input: inputMode,
      keyboard: keyboardInTopBar,
      help,
    });
    inputMode = row.input;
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
    topBarScoped: windowedBar,
    fold: null,
  };
}

/**
 * The Galaxy's bent-fold chrome: the ordinary Galaxy grammar laid out inside the controls'
 * page, and the stream alone on the other page. Flex docks the bar below the crease at the
 * deck's own top pad, so the Display card's deck plan lines up under it. Null when the IME
 * covers the Flex deck: the flat grammar then keeps the bar in view above the crease.
 */
function deriveGalaxyFoldChrome(
  input: MirrorChromeInput,
  hinge: MirrorHinge,
  w: number,
  h: number,
): MirrorChrome | null {
  const safe = input.safeArea;
  const keyboard = clampNonNegative(input.keyboardReservedHeight);
  const right = w - safe.right;
  const floor = resolvedKeyboardTop({ windowHeight: h, safeArea: safe, keyboardHeight: keyboard });
  if (hinge.orientation === "horizontal") {
    const creaseTop = hinge.rect.y - HINGE_CLEARANCE;
    const creaseBottom = hinge.rect.y + hinge.rect.height + HINGE_CLEARANCE;
    const barTop = creaseBottom + MIRROR_DOCKED_TOP_PAD;
    if (barTop + GALAXY_BAR_HEIGHT > floor) return null;
    const controls = deriveMirrorChrome({
      ...input,
      hinge: null,
      safeArea: { ...safe, top: barTop },
    });
    const picturePage: MirrorRect = {
      x: safe.left,
      y: safe.top,
      width: clampNonNegative(right - safe.left),
      height: clampNonNegative(creaseTop - safe.top),
    };
    return {
      ...controls,
      content: picturePage,
      fold: {
        posture: "flex",
        picturePage,
        controlsPage: {
          x: safe.left,
          y: creaseBottom,
          width: picturePage.width,
          height: clampNonNegative(h - safe.bottom - creaseBottom),
        },
        glass: { x: 0, y: 0, width: w, height: clampNonNegative(creaseTop) },
      },
    };
  }
  const creaseLeft = hinge.rect.x - HINGE_CLEARANCE;
  const creaseRight = hinge.rect.x + hinge.rect.width + HINGE_CLEARANCE;
  const controlsLeft = bookControlsSide(hinge, w) === "left";
  // The controls page is laid out as its own window: its far edge is the crease.
  const controls = deriveMirrorChrome({
    ...input,
    hinge: null,
    safeArea: controlsLeft
      ? { ...safe, right: Math.max(safe.right, w - creaseLeft) }
      : { ...safe, left: Math.max(safe.left, creaseRight) },
  });
  const pageLeft = controlsLeft ? Math.max(safe.left, creaseRight) : safe.left;
  const pageRight = controlsLeft ? right : Math.min(right, creaseLeft);
  const picturePage: MirrorRect = {
    x: pageLeft,
    y: safe.top,
    width: clampNonNegative(pageRight - pageLeft),
    height: clampNonNegative(floor - safe.top),
  };
  const controlsPage: MirrorRect = controlsLeft
    ? {
        x: safe.left,
        y: safe.top,
        width: clampNonNegative(creaseLeft - safe.left),
        height: clampNonNegative(h - safe.bottom - safe.top),
      }
    : {
        x: creaseRight,
        y: safe.top,
        width: clampNonNegative(right - creaseRight),
        height: clampNonNegative(h - safe.bottom - safe.top),
      };
  const glassLeft = controlsLeft ? creaseRight : 0;
  const glassRight = controlsLeft ? w : creaseLeft;
  return {
    ...controls,
    content: picturePage,
    fold: {
      posture: "book",
      picturePage,
      controlsPage,
      glass: { x: glassLeft, y: 0, width: clampNonNegative(glassRight - glassLeft), height: h },
    },
  };
}

/** Air between the chooser's header and the chrome floating above it. */
const CHOOSER_HEADER_GAP = 12;

/**
 * The shortest fold page the chooser still draws on instead of a sliver: under
 * this, a keyboard-crowded lower page gives way to the upper one.
 */
export const CHOOSER_PAGE_MIN = 160;

/**
 * The one page of an active fold the chooser draws on, in window space: the
 * roomier side of a book fold (away from the rail), or the lower page of a
 * laptop fold while it clears the keyboard, else the upper one. With no active
 * band the whole slot stays available.
 */
export function deriveChooserPage(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly slot: MirrorRect;
  readonly hinge: MirrorHinge | null;
  readonly keyboardHeight?: number;
  /** The Duo rail, so a book page on its side never wins on width alone. */
  readonly rail?: MirrorRect | null;
}): MirrorRect {
  const { slot, hinge } = input;
  if (hinge === null || hinge.bent === false) return slot;
  const slotRight = slot.x + slot.width;
  const slotBottom = slot.y + slot.height;
  const creaseLeft = hinge.rect.x - HINGE_CLEARANCE;
  const creaseRight = hinge.rect.x + hinge.rect.width + HINGE_CLEARANCE;

  if (hinge.orientation === "vertical" && creaseLeft < slotRight && slot.x < creaseRight) {
    const left: MirrorRect = {
      x: slot.x,
      y: slot.y,
      width: Math.max(0, Math.min(slotRight, creaseLeft) - slot.x),
      height: slot.height,
    };
    const right: MirrorRect = {
      x: Math.max(slot.x, creaseRight),
      y: slot.y,
      width: Math.max(0, slotRight - Math.max(slot.x, creaseRight)),
      height: slot.height,
    };
    // The rail sits on one page: the other keeps the full column for content.
    const rail = input.rail ?? null;
    const usable = (page: MirrorRect) => {
      if (rail === null) return page.width;
      const shared = Math.max(
        0,
        Math.min(page.x + page.width, rail.x + rail.width) - Math.max(page.x, rail.x),
      );
      return Math.max(0, page.width - shared);
    };
    return usable(right) > usable(left) ? right : left;
  }

  const creaseTop = hinge.rect.y - HINGE_CLEARANCE;
  const creaseBottom = hinge.rect.y + hinge.rect.height + HINGE_CLEARANCE;
  if (hinge.orientation === "horizontal" && creaseTop < slotBottom && slot.y < creaseBottom) {
    const upper: MirrorRect = {
      x: slot.x,
      y: slot.y,
      width: slot.width,
      height: Math.max(0, Math.min(slotBottom, creaseTop) - slot.y),
    };
    const lower: MirrorRect = {
      x: slot.x,
      y: Math.max(slot.y, creaseBottom),
      width: slot.width,
      height: Math.max(0, slotBottom - Math.max(slot.y, creaseBottom)),
    };
    const keyboardTop =
      (input.keyboardHeight ?? 0) > 0
        ? Math.max(0, input.window.height - (input.keyboardHeight ?? 0))
        : input.window.height;
    const lowerUsable = Math.max(0, Math.min(lower.y + lower.height, keyboardTop) - lower.y);
    if (lower.height > 0 && lowerUsable >= CHOOSER_PAGE_MIN) return lower;
    if (upper.height > 0) return upper;
  }
  return slot;
}

/**
 * The slot the window chooser mounts in: the picture slot, grown under a
 * laptop fold to the keyboard when deriveChooserPage would take the lower
 * page. The picture stops above the hinge, so a chooser given only that slot
 * never reaches the free lower page.
 */
export function deriveChooserSlot(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly slot: MirrorRect;
  readonly hinge: MirrorHinge | null;
  readonly keyboardHeight?: number;
  readonly rail?: MirrorRect | null;
}): MirrorRect {
  const { slot, hinge } = input;
  if (hinge === null || hinge.bent === false || hinge.orientation !== "horizontal") return slot;
  const creaseBottom = hinge.rect.y + hinge.rect.height + HINGE_CLEARANCE;
  if (slot.y + slot.height >= creaseBottom) return slot;
  const keyboardTop =
    (input.keyboardHeight ?? 0) > 0
      ? Math.max(0, input.window.height - (input.keyboardHeight ?? 0))
      : input.window.height;
  if (keyboardTop <= creaseBottom) return slot;
  const grown: MirrorRect = {
    x: slot.x,
    y: slot.y,
    width: slot.width,
    height: keyboardTop - slot.y,
  };
  return deriveChooserPage({ ...input, slot: grown }).y >= creaseBottom ? grown : slot;
}

/**
 * The window chooser covers the picture slot, so its header clears the chrome
 * drawn above it: the safe edges resolve against the slot, and the top bar or
 * rail pushes it inward. An active fold narrows it to one page, keeping every
 * card, app row and switch off the band.
 */
export function deriveChooserPadding(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: MirrorInsets;
  readonly slot: MirrorRect;
  readonly topBar: MirrorRect | null;
  readonly rail: MirrorRect | null;
  readonly bottom: number;
  /** The active fold, when the slot spans it. */
  readonly hinge?: MirrorHinge | null;
  readonly keyboardHeight?: number;
}): MirrorInsets {
  const { slot, safeArea: safe } = input;
  const slotRight = slot.x + slot.width;
  const baseTop = clampNonNegative(safe.top - slot.y);
  const baseLeft = clampNonNegative(safe.left - slot.x);
  const baseRight = clampNonNegative(safe.right - (input.window.width - slotRight));
  const topBar = input.topBar;
  const rail = input.rail;
  // Only the rail's own overlap with the slot is reserved. A left rail that
  // ends at the slot's left edge takes nothing from the list, while a right
  // rail still stops the content at its near edge.
  const railOverlap =
    rail === null
      ? 0
      : Math.max(0, Math.min(slotRight, rail.x + rail.width) - Math.max(slot.x, rail.x));
  // One page of an active fold: the list keeps off the band on every side,
  // and the header row follows the same page as the cards.
  const page = deriveChooserPage({
    window: input.window,
    slot,
    hinge: input.hinge ?? null,
    keyboardHeight: input.keyboardHeight ?? 0,
    rail,
  });
  const slotBottom = slot.y + slot.height;
  return {
    top: Math.max(
      CHOOSER_HEADER_GAP,
      baseTop,
      page.y - slot.y,
      topBar === null ? 0 : topBar.y + topBar.height + CHOOSER_HEADER_GAP - slot.y,
    ),
    right: Math.max(baseRight, railOverlap, slotRight - (page.x + page.width)),
    bottom: Math.max(input.bottom, slotBottom - (page.y + page.height)),
    left: Math.max(baseLeft, page.x - slot.x),
  };
}

/**
 * The chrome input at rest: the IME, the key accessory and a notice are
 * temporary bands that come and go, so they are never part of the size a
 * "Match this device" virtual display is created with.
 */
export function restingChromeInput(input: MirrorChromeInput): MirrorChromeInput {
  return { ...input, keyboardReservedHeight: 0, keysOpen: false };
}

/**
 * The picture slot a "Match this device" request asks the Mac for: the resting chrome's
 * picture, or the whole window when the resting layout draws the picture there (the floating
 * Duo toolbar, the Android overlay grammar). The live slot still bounds input; only the
 * virtual display request uses this, so a keyboard that comes and goes never reshapes it.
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
  options: {
    readonly inputMode: boolean;
    readonly help: boolean;
    readonly keyboard: boolean;
    readonly microphone?: boolean;
  },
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
  // The microphone sits right after Display and owns no anchored surface.
  if (options.microphone === true) y += step;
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
  readonly microphone?: boolean;
}): number {
  // One button per item; the divider overlays a gap and consumes no height.
  const buttons =
    3 + (options.microphone ? 1 : 0) + (options.inputMode ? 1 : 0) + (options.help ? 1 : 0);
  const top = buttons * DUO_RAIL_BUTTON_SIZE + buttons * DUO_RAIL_GAP;
  return options.keyboard ? top + DUO_RAIL_GAP + DUO_RAIL_GAP + DUO_RAIL_BUTTON_SIZE : top;
}
