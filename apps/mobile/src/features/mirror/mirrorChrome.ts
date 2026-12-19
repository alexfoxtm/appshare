/**
 * Pure chrome geometry for the Mirror route (rail spec §3): reserved bands first, the picture
 * strictly inside what remains. Where UIKit stands its bars on an edge (the iPhone Duo), the
 * system's own bar holds every control and the picture takes the rest; everywhere else the
 * top bar plus corner buttons, the Neon horizontal grammar, from real insets.
 */

import { resolvedKeyboardTop } from "./mirrorInsets.ts";
import { bookControlsSide, type MirrorHinge, type MirrorRect } from "./mirrorLayout.ts";
import { deriveSharedTopBand } from "../../lib/reserved-regions.ts";
import { deriveWindowSizeClass } from "../../lib/window-size-class";
import { duoStatusBottom, type DuoRailRegion } from "../../lib/duoRail.ts";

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
  /** UIKit's height class; absent from binaries that predate it. */
  readonly verticalSizeClass?: "compact" | "regular";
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
  /** The round keyboard button: bottom-right, in the top bar when short, or the vertical side bar's own bottom item (null: the rail owns it). */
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
   * The column the system's vertical bar stands in, full height on its edge, or null
   * where the controls are in the top strip.
   */
  readonly sideBar: MirrorRect | null;
  /** The bar's item lane: its column between the safe top and the safe floor. */
  readonly sideBarItems: MirrorRect | null;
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
export type MirrorGalaxyFold =
  | {
      readonly posture: "flex";
      /** The stream's page, inside the safe area and clear of the crease. */
      readonly picturePage: MirrorRect;
      /** The page below the crease: the control surface. */
      readonly controlsPage: MirrorRect;
      /**
       * The glass Fill may reach: the stream's page out to the window edges,
       * never across the crease.
       */
      readonly glass: MirrorRect;
      /**
       * The action row on the controls page's bottom edge, above the IME and
       * the navigation bar: close, display, input, help, more and keyboard.
       */
      readonly actionRow: MirrorRect;
      /**
       * The touchpad surface filling what the action row and the key strip
       * leave: pointer moves, clicks and drags over the Mac picture above.
       */
      readonly touchpad: MirrorRect;
    }
  | {
      readonly posture: "book";
      readonly picturePage: MirrorRect;
      readonly controlsPage: MirrorRect;
      readonly glass: MirrorRect;
    };

const HINGE_CLEARANCE = 8;
const CHROME_GAP = 4;
const GALAXY_TARGET = 48;
const GALAXY_INSET = 12;
const GALAXY_BAR_HEIGHT = 56;
/** The least touchpad a Flex page draws above its action row. */
const GALAXY_TOUCHPAD_MIN = 48;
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

/**
 * The crease divides the picture. The system reports a reserved region only
 * while it is active, so a reported fold is in the way even when iOS gives no
 * angle (`bent: null`); `false` is the one report that says flat. A horizontal
 * fold is also passed only while the stage splits it or the fold is bent.
 */
function creaseDivides(hinge: MirrorHinge | null): hinge is MirrorHinge {
  return hinge !== null && hinge.bent !== false;
}

/**
 * The page a rect keeps beside a vertical fold: the wider side, clear of the
 * band. A rect that does not meet the band is already one page and unchanged.
 */
function pageBesideVerticalFold(rect: MirrorRect, hinge: MirrorHinge | null): MirrorRect {
  if (hinge === null || hinge.orientation !== "vertical" || !creaseDivides(hinge)) return rect;
  const creaseLeft = hinge.rect.x - HINGE_CLEARANCE;
  const creaseRight = hinge.rect.x + hinge.rect.width + HINGE_CLEARANCE;
  const left: MirrorRect = {
    x: rect.x,
    y: rect.y,
    width: clampNonNegative(Math.min(rect.x + rect.width, creaseLeft) - rect.x),
    height: rect.height,
  };
  const rightStart = Math.max(rect.x, creaseRight);
  const right: MirrorRect = {
    x: rightStart,
    y: rect.y,
    width: clampNonNegative(rect.x + rect.width - rightStart),
    height: rect.height,
  };
  return right.width > left.width ? right : left;
}

/** Moves every rect of a chrome plan into window space from its page's origin. */
function offsetMirrorChrome(chrome: MirrorChrome, dx: number, dy: number): MirrorChrome {
  const shift = (rect: MirrorRect | null): MirrorRect | null =>
    rect === null ? null : { ...rect, x: rect.x + dx, y: rect.y + dy };
  return {
    ...chrome,
    topBar: shift(chrome.topBar),
    bottomBand: shift(chrome.bottomBand) ?? chrome.bottomBand,
    keyboardButton: shift(chrome.keyboardButton),
    clipboardButton: shift(chrome.clipboardButton),
    keysStrip: shift(chrome.keysStrip),
    sideBar: shift(chrome.sideBar),
    sideBarItems: shift(chrome.sideBarItems),
    content: shift(chrome.content) ?? chrome.content,
  };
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

/** No iPad window that fills its screen is this short on either side; every iPhone is. */
const COMPACT_WINDOW_SHORT_SIDE = 600;

/**
 * A full-screen window that is compact in either axis takes the phone's top bar; one regular in
 * both takes the tablet's. The size classes decide, never the idiom. A binary that predates the
 * vertical class measures the window's short side instead.
 */
export function mirrorCompactWindow(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly metrics?: Pick<MirrorRailMetrics, "horizontalSizeClass" | "verticalSizeClass"> | null;
}): boolean {
  const metrics = input.metrics;
  if (metrics?.horizontalSizeClass !== undefined && metrics.verticalSizeClass !== undefined) {
    return metrics.horizontalSizeClass === "compact" || metrics.verticalSizeClass === "compact";
  }
  return Math.min(input.window.width, input.window.height) < COMPACT_WINDOW_SHORT_SIDE;
}

/** Where the system reports its vertical navigation bar, if anywhere. */
export type MirrorVerticalBarEdge = "none" | "left" | "right";

/** Which grammar draws the session controls: the top strip or the system's side bar. */
export type MirrorBarPlacement = "topStrip" | "verticalBar";

/**
 * Where the Mirror session controls go: the system's own bar wherever UIKit stands bars on an
 * edge (the trait, never the device), and the horizontal top strip everywhere else.
 */
export function mirrorBarPlacement(input: {
  readonly verticalBarEdge: MirrorVerticalBarEdge;
}): MirrorBarPlacement {
  return input.verticalBarEdge === "none" ? "topStrip" : "verticalBar";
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

/**
 * Whether the app window is smaller than the screen under it in either
 * orientation, within a dp of rounding: iPadOS Slide Over, Split View and
 * Stage Manager. Only iPadOS asks; an iPhone or Android window lays out from
 * its own window size, never the screen's.
 */
export function windowIsSmallerThanScreen(
  window: { readonly width: number; readonly height: number },
  screen: { readonly width: number; readonly height: number },
): boolean {
  return (
    Math.min(window.width, window.height) < Math.min(screen.width, screen.height) - 1 ||
    Math.max(window.width, window.height) < Math.max(screen.width, screen.height) - 1
  );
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
 * row, keys strip or corner band), the active fold, then the rest. On the Duo
 * the system bar keeps its column and the picture keeps one page of the fold;
 * a flat or absent fold leaves the whole window.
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
      sideBar: null,
      sideBarItems: null,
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
  const verticalBarEdge = input.metrics?.verticalBarEdge ?? "none";

  if (!android && mirrorBarPlacement({ verticalBarEdge }) === "verticalBar") {
    // The system's bar floats over the picture with its own glass: its column is
    // never reserved, so the picture runs to the window edge under it. Every other
    // edge keeps its own inset, one side at a time. A frame whose bounds are not
    // this window is stale and is ignored.
    const stageMetrics =
      input.metrics !== null &&
      input.metrics !== undefined &&
      Math.abs(input.metrics.width - w) <= 0.5 &&
      Math.abs(input.metrics.height - h) <= 0.5
        ? input.metrics
        : null;
    const stageSafe = stageMetrics?.safeArea ?? safe;
    const top = clampNonNegative(stageSafe.top);
    const bottom = clampNonNegative(stageSafe.bottom);
    // The status pill shares the bar's band, so the rail starts under the pill's
    // own reported frame instead of the bare safe inset it may reach past.
    const railTop = Math.min(
      h,
      duoStatusBottom({
        width: w,
        height: h,
        safeArea: stageSafe,
        rightBarInsets: stageMetrics?.rightBarInsets,
        reservedRegions: stageMetrics?.reservedRegions,
        edge: verticalBarEdge === "left" ? "left" : "right",
      }),
    );
    const left = Math.min(w, clampNonNegative(stageSafe.left));
    const right = Math.max(left, w - clampNonNegative(stageSafe.right));
    const bar: MirrorRect =
      verticalBarEdge === "left"
        ? { x: 0, y: 0, width: left, height: h }
        : { x: right, y: 0, width: w - right, height: h };
    // The picture's span: under the bar on its side, inset on the other.
    let pictureLeft = verticalBarEdge === "left" ? 0 : left;
    let pictureRight = verticalBarEdge === "right" ? w : right;
    // A bent book fold divides the window: the picture keeps to the wider pane, clear of it.
    // Flat open, or a crease with no reported bend, one picture spans it.
    if (creaseDivides(hinge) && hinge.orientation === "vertical") {
      const foldLeft = hinge.rect.x - HINGE_CLEARANCE;
      const foldRight = hinge.rect.x + hinge.rect.width + HINGE_CLEARANCE;
      if (foldRight > pictureLeft && foldLeft < pictureRight) {
        if (pictureRight - foldRight >= foldLeft - pictureLeft) pictureLeft = foldRight;
        else pictureRight = foldLeft;
      }
    }
    // A horizontal crease is the laptop posture: the picture keeps to the upper pane while
    // the stage splits it (the split toggle is on).
    const hingeTop =
      hinge !== null &&
      hinge.orientation === "horizontal" &&
      (hinge.bent === true || hinge.bent === null)
        ? hinge.rect.y - HINGE_CLEARANCE
        : null;
    const keyStripHeight = android ? 48 : 44;
    let keysStrip: MirrorRect | null = null;
    // The picture keeps the whole free height under the IME and the key row:
    // both float over it like the rail, so only a laptop hinge shortens it.
    // Fitting the picture into the keyboard-reduced slot is what squeezed a
    // 16:9 stream to ~75% width with black side bands.
    const pictureBottom = Math.min(h - bottom, hingeTop ?? Number.POSITIVE_INFINITY);
    // The key row shares the edge column with the floating rail: it spans the
    // keyboard's width only up to the rail's band, so the rail's controls never
    // sit on its end (the leading edge in book posture, the trailing in flat).
    const keyRowLeft = verticalBarEdge === "left" ? left : 0;
    const keyRowRight = verticalBarEdge === "left" ? w : right;
    if (keyboard > 0) {
      const stripY = h - Math.max(keyboard, bottom) - keyStripHeight;
      if (stripY >= top) {
        keysStrip = {
          x: keyRowLeft,
          y: stripY,
          width: Math.max(0, keyRowRight - keyRowLeft),
          height: keyStripHeight,
        };
      }
    } else if (input.keysOpen === true) {
      const stripY = h - Math.max(bottom, 8) - keyStripHeight;
      keysStrip = { x: 0, y: stripY, width: w, height: keyStripHeight };
    }
    // One inset on both ends of the free axis (the deeper one) centres the
    // stream, so a Fit picture keeps equal bands. Hung from the top inset it
    // sits high whenever the floor inset is the deeper one (the Duo's home
    // indicator against its status area).
    const contentTop = Math.min(pictureBottom, Math.max(top, bottom));
    return {
      device,
      vertical: true,
      topBar: null,
      bottomBand: { x: left, y: h - bottom, width: 0, height: 0 },
      keyboardButton: null,
      keyboardInTopBar: false,
      topBarHelp: true,
      topBarInput: true,
      clipboardButton: null,
      keysStrip,
      sideBar: bar,
      sideBarItems: {
        x: bar.x,
        y: railTop,
        width: bar.width,
        height: Math.max(0, h - railTop - bottom),
      },
      content: {
        x: pictureLeft,
        y: contentTop,
        width: Math.max(0, pictureRight - pictureLeft),
        height: Math.max(0, pictureBottom - contentTop),
      },
      topBarScoped: false,
      fold: null,
    };
  }

  if (android && hinge !== null && hinge.bent === true) {
    const fold = deriveGalaxyFoldChrome(input, hinge, w, h);
    if (fold !== null) return fold;
  }

  // A vertical fold splits the window into two pages. Lay the whole grammar
  // out in one of them (the wider side) instead of drawing the bar or the
  // picture across the band, then move the plan back into window space. This
  // is the same layout in every posture, only the page changes.
  const foldPage = pageBesideVerticalFold({ x: 0, y: 0, width: w, height: h }, hinge);
  if (foldPage.x > 0 || foldPage.width < w) {
    const page = deriveMirrorChrome({
      ...input,
      // The fold's page is still the same Duo; only its width changed.
      duo: device === "duo" || input.duo === true,
      window: { width: foldPage.width, height: h },
      safeArea: {
        top: safe.top,
        bottom: safe.bottom,
        left: clampNonNegative(safe.left - foldPage.x),
        right: clampNonNegative(safe.right - (w - foldPage.x - foldPage.width)),
      },
      hinge: null,
    });
    return offsetMirrorChrome(page, foldPage.x, 0);
  }

  const iphone = device === "iphone";
  // The lower deck starts under a horizontal hinge; content stays above it.
  const tabletop =
    hinge !== null &&
    hinge.orientation === "horizontal" &&
    (hinge.bent === true || hinge.bent === null);
  const hingeBottom = tabletop
    ? (hinge as MirrorHinge).rect.y + (hinge as MirrorHinge).rect.height + HINGE_CLEARANCE
    : 0;
  const nominalBarHeight = android ? GALAXY_BAR_HEIGHT : 52;
  // The Duo's controls take the free lower page of a clamshell fold: the
  // picture owns the upper one, and the bar draws wholly under the crease
  // instead of sharing the picture's page. With no lower page to hold it,
  // the bar stays on top.
  const controlsBelowFold =
    tabletop && device === "duo" && h - safe.bottom - nominalBarHeight >= hingeBottom + CHROME_GAP;
  // The Duo's status block covers one end of the top band: share that band,
  // as Safari does, instead of drawing controls under system chrome. A frame
  // from another host size (a fold page, a stale report) cannot place it. A
  // bar on the lower page is not in that band, so it takes the plain insets.
  const sharedBand = controlsBelowFold
    ? null
    : deriveSharedTopBand(
        input.metrics !== null &&
          input.metrics !== undefined &&
          Math.abs(input.metrics.width - w) <= 0.5
          ? input.metrics
          : null,
      );
  const topBarHeight = sharedBand
    ? Math.max(sharedBand.height, nominalBarHeight)
    : nominalBarHeight;
  const round = android ? GALAXY_TARGET : 44;
  const edgeInset = android ? GALAXY_INSET : 16;
  // A compact-height window has no room for the resting corner band.
  const cornerBand = sizeClass.height === "compact" ? 0 : android ? 56 : 52;
  const keyStripHeight = android ? 48 : 44;
  const available = w - safe.left - safe.right;
  // A windowed iPad keeps the system's window buttons clear on the leading
  // edge and a 12 pt trailing margin; full screen keeps the plain safe area.
  const windowedBar = device === "ipad" && input.windowed === true;
  const bar = sharedBand
    ? {
        leading: Math.max(safe.left, sharedBand.left),
        trailing: Math.max(safe.right, sharedBand.right),
      }
    : mirrorTopBarInsets({ windowed: windowedBar, safeArea: safe });
  const barWidth = Math.max(0, w - bar.leading - bar.trailing);
  // The iPhone bar sits 4 pt under the real safe top in both orientations:
  // landscape has no Dynamic Island to reserve for. The iPad keeps its 24 pt
  // pill reservation; Android's bar starts at the safe top.
  const topBarY = sharedBand
    ? 0
    : controlsBelowFold
      ? hingeBottom + CHROME_GAP
      : iphone
        ? safe.top + 4
        : android
          ? safe.top
          : Math.max(safe.top, 24) + 4;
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
  // Where the picture starts: under the strip, or at the safe top when the
  // strip is on the other page of a clamshell fold.
  const pictureTop = controlsBelowFold ? safe.top : topFloor;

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
  // The Duo keeps the keyboard toggle in its bar: the accessory row beside the
  // fold holds keys only, so no round button floats at its end.
  const barKeepsKeyboard = device === "duo";
  if (keyboard > 0) {
    // The single-row accessory strip docks immediately above the IME; the
    // resting corner button moves into it (never duplicates). When the IME
    // leaves no room below the bar, no strip is invented and the bar owns the
    // one Keyboard button instead.
    const stripY = keyboardTop - keyStripHeight;
    const stripTop = stripY - CHROME_GAP;
    if (stripY >= Math.max(topFloor, hingeBottom) && stripTop - pictureTop >= pictureFloor) {
      keysStrip = {
        x: safe.left,
        y: stripY,
        width: Math.max(0, available),
        height: keyStripHeight,
      };
      bottomCeiling = stripY - CHROME_GAP;
      // The strip's pinned hide button is the one Hide action, except on the
      // Duo where the bar keeps the toggle and the strip stays keys-only.
      if (barKeepsKeyboard) keyboardInTopBar = true;
      else keyboardDrawn = false;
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
    // The strip's pinned close button owns the action, except on the Duo
    // where the bar's toggle closes the row.
    if (barKeepsKeyboard) keyboardInTopBar = true;
    else keyboardDrawn = false;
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
    sideBar: null,
    sideBarItems: null,
    content: {
      x: safe.left,
      y: pictureTop,
      width: Math.max(0, available),
      height: Math.max(0, contentBottom - pictureTop),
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
    const pageLeft = safe.left;
    const pageWidth = clampNonNegative(right - safe.left);
    // The action row keeps the controls page's bottom edge, on the floor the
    // IME and the navigation bar leave. It never crosses the crease.
    const rowY = floor - GALAXY_BAR_HEIGHT;
    // A touchpad with no room above the row is no Flex page: the flat grammar
    // keeps the bar in view instead.
    if (rowY - CHROME_GAP - creaseBottom < GALAXY_TOUCHPAD_MIN) return null;
    const actionRow: MirrorRect = {
      x: pageLeft,
      y: rowY,
      width: pageWidth,
      height: GALAXY_BAR_HEIGHT,
    };
    const keyStripHeight = 48;
    const stripY = rowY - CHROME_GAP - keyStripHeight;
    // The key row takes the touchpad's top only when a real touchpad stays
    // under it; the action row keeps its own Keyboard button either way.
    const keysStrip: MirrorRect | null =
      (keyboard > 0 || input.keysOpen === true) &&
      stripY - CHROME_GAP - creaseBottom >= GALAXY_TOUCHPAD_MIN
        ? { x: pageLeft, y: stripY, width: pageWidth, height: keyStripHeight }
        : null;
    const touchpadTop = creaseBottom;
    const touchpadBottom = (keysStrip === null ? rowY : keysStrip.y) - CHROME_GAP;
    const touchpad: MirrorRect = {
      x: pageLeft,
      y: touchpadTop,
      width: pageWidth,
      height: clampNonNegative(touchpadBottom - touchpadTop),
    };
    const picturePage: MirrorRect = {
      x: pageLeft,
      y: safe.top,
      width: pageWidth,
      height: clampNonNegative(creaseTop - safe.top),
    };
    const controlsPage: MirrorRect = {
      x: pageLeft,
      y: creaseBottom,
      width: pageWidth,
      height: clampNonNegative(h - safe.bottom - creaseBottom),
    };
    // The action row is the whole bar, so its items follow the same fit rules
    // as the flat one; Keyboard always has its slot there.
    const help = pageWidth >= 360;
    const inputMode = galaxyTopBarSlots(pageWidth) >= 5;
    return {
      device: "galaxy",
      vertical: false,
      topBar: actionRow,
      bottomBand: actionRow,
      keyboardButton: null,
      keyboardInTopBar: true,
      topBarHelp: help,
      topBarInput: inputMode,
      clipboardButton: null,
      keysStrip,
      sideBar: null,
      sideBarItems: null,
      content: picturePage,
      topBarScoped: false,
      fold: {
        posture: "flex",
        picturePage,
        controlsPage,
        glass: { x: 0, y: 0, width: w, height: clampNonNegative(creaseTop) },
        actionRow,
        touchpad,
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

/** One decimal, so a logged rect reads as the layout's own numbers. */
function roundTenth(value: number): number {
  return Math.round(value * 10) / 10;
}

function formatRect(rect: MirrorRect): string {
  return `{x:${roundTenth(rect.x)} y:${roundTenth(rect.y)} w:${roundTenth(rect.width)} h:${roundTenth(rect.height)}}`;
}

/**
 * The dev log line for a fold pass: the crease the system reports, the bar the
 * chrome draws and whether they meet. Logcat then carries what the screenshot
 * shows; the bar must miss the hinge in every posture, book included.
 */
export function foldBarAuditLine(hinge: MirrorHinge, bar: MirrorRect): string {
  const meets =
    hinge.rect.x < bar.x + bar.width &&
    bar.x < hinge.rect.x + hinge.rect.width &&
    hinge.rect.y < bar.y + bar.height &&
    bar.y < hinge.rect.y + hinge.rect.height;
  return `[mirror] fold=${hinge.orientation} hinge=${formatRect(hinge.rect)} bar=${formatRect(bar)} intersect=${meets}`;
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
  /** The vertical side bar, so a book page on its side never wins on width alone. */
  readonly rail?: MirrorRect | null;
}): MirrorRect {
  const { slot, hinge } = input;
  if (!creaseDivides(hinge)) return slot;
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
  if (!creaseDivides(hinge) || hinge.orientation !== "horizontal") return slot;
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
  const pageBottom = page.y + page.height;
  // The search field's keyboard belongs to the chooser, not the Mac: its rows
  // scroll above the IME even when the slot reaches behind it.
  const keyboardTop =
    (input.keyboardHeight ?? 0) > 0
      ? Math.max(0, input.window.height - (input.keyboardHeight ?? 0))
      : input.window.height;
  return {
    top: Math.max(
      CHOOSER_HEADER_GAP,
      baseTop,
      page.y - slot.y,
      topBar === null ? 0 : topBar.y + topBar.height + CHOOSER_HEADER_GAP - slot.y,
    ),
    right: Math.max(baseRight, railOverlap, slotRight - (page.x + page.width)),
    bottom: Math.max(input.bottom, slotBottom - pageBottom, pageBottom - keyboardTop),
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

/** The room the key row keeps clear on each side, in the strip's own points. */
export type MirrorKeyRowClearance = {
  readonly left: number;
  readonly right: number;
};

/**
 * The least visible room between the key row and a floating control it shares
 * a band with. The reserved inset is the control's overlap plus this gap, so
 * the last key and the scroll chevron never sit against its edge.
 */
export const KEY_ROW_CONTROL_GAP = 8;

/**
 * The key row's content clearance around a floating rail - the one the row
 * still runs under (a relocated panel on the fallback edge) or the one it ends
 * beside (the Duo's vertical bar) - so its first or last key can scroll out
 * with a visible gap. The row itself stays as wide as the keyboard.
 */
export function mirrorKeyRowClearance(input: {
  readonly strip: MirrorRect | null;
  readonly rail: MirrorRect | null;
  /** Visible room past the control; defaults to {@link KEY_ROW_CONTROL_GAP}. */
  readonly gap?: number;
}): MirrorKeyRowClearance {
  const strip = input.strip;
  const rail = input.rail;
  if (strip === null || rail === null || strip.width <= 0 || rail.width <= 0) {
    return { left: 0, right: 0 };
  }
  const gap = Math.max(0, input.gap ?? KEY_ROW_CONTROL_GAP);
  const stripCenter = strip.x + strip.width / 2;
  const railCenter = rail.x + rail.width / 2;
  // The visible gap the rail leaves on its side, whether it overlaps the row
  // or only ends beside it: an overlap reserves itself plus the gap, an
  // adjacent rail reserves just the gap, and a distant one reserves nothing.
  const room = (distance: number) => Math.max(0, gap - Math.max(0, distance));
  const overlap =
    railCenter < stripCenter ? rail.x + rail.width - strip.x : strip.x + strip.width - rail.x;
  const inset = Math.max(0, overlap) + room(-overlap);
  return railCenter < stripCenter ? { left: inset, right: 0 } : { left: 0, right: inset };
}

/** The tucked rail's way back: one small icon-only glass target, sized to the platform. */
export const SHOW_CONTROLS_SIZE = { width: 44, height: 44 } as const;
/** Android's touch target is 48 dp where iOS is 44 pt. */
export const SHOW_CONTROLS_ANDROID_SIZE = 48;
/** The breathing room between the handle and the pill or the hardware edge. */
export const SHOW_CONTROLS_MARGIN = 8;

/**
 * The tucked rail's reveal handle. It sits on the rail's edge and starts below
 * the status pill's lower edge, so it is never drawn over the system block.
 * The horizontal edge is the rail's own: the target hugs it, and the window
 * clamp keeps it whole on a narrow pane.
 */
export function deriveShowControlsFrame(input: {
  readonly window: { readonly width: number; readonly height: number };
  /** The rail the handle replaces; null before the owner is known. */
  readonly rail: MirrorRect | null;
  readonly edge: "left" | "right";
  /** The first free top: the pill's lower edge in rail postures. */
  readonly top: number;
  readonly size?: { readonly width: number; readonly height: number };
}): MirrorRect {
  const size = input.size ?? SHOW_CONTROLS_SIZE;
  const width = Math.max(0, Math.min(size.width, input.window.width));
  const height = Math.max(0, Math.min(size.height, input.window.height));
  const margin = SHOW_CONTROLS_MARGIN;
  const edgeX =
    input.rail === null
      ? input.edge === "left"
        ? 0
        : input.window.width
      : input.edge === "left"
        ? input.rail.x
        : input.rail.x + input.rail.width;
  const wanted = input.edge === "left" ? edgeX + margin : edgeX - margin - width;
  const x = Math.min(Math.max(0, wanted), Math.max(0, input.window.width - width));
  const y = Math.min(Math.max(0, input.top), Math.max(0, input.window.height - height));
  return { x, y, width, height };
}
