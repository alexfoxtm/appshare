/**
 * Pure viewer geometry for the Mirror route: one hierarchy on every device class, picking
 * the rectangles and capsule mode the screens draw, with no platform, view or wire
 * dependency. The mirror module owns zoom and fit; this only places picture, deck, capsule
 * and popover. On a tabletop the deck stays inside safe top, hinge and keyboard.
 */

import { MOBILE_MIRROR_DECK } from "../../lib/designTokens";
import { deriveWindowSizeClass } from "../../lib/window-size-class";
import { resolvedKeyboardTop } from "./mirrorInsets.ts";

export type MirrorRect = {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
};

export type MirrorHinge = {
  /** A horizontal fold spans the width (tabletop/laptop); vertical is book. */
  readonly orientation: "horizontal" | "vertical";
  /**
   * True while the fold is bent. Null while the OS reports a crease with no
   * angle (iOS `UIHingeInteraction` today): the laptop split then follows the
   * `splitAtFold` user toggle instead.
   */
  readonly bent: boolean | null;
  readonly rect: MirrorRect;
};

export type MirrorLayoutInput = {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly hinge: MirrorHinge | null;
  readonly screenReader: boolean;
  readonly keyboardHeight: number;
  /** "Split at fold" user toggle; default true. Only read when bent is null. */
  readonly splitAtFold: boolean;
  /**
   * Measured docked capsule height and its top padding. Defaults to the
   * capsule's nominal 56/12. The stage passes its `onLayout` height and
   * `MIRROR_DOCKED_TOP_PAD`, so this pure module never imports the capsule
   * component.
   */
  readonly dockedCapsule?: {
    readonly height: number;
    readonly pad: number;
  };
  /**
   * The gesture lane's trackpad deck once a producer exists. The docked panel
   * never draws over it; the floating rail and card planners take it directly.
   */
  readonly inputDeck?: MirrorRect | null;
};

export type MirrorPosture = "flat" | "laptop" | "book";

/** Where the display-options card sits while the popover is open. */
export type MirrorDeckPlacement = "below" | "beside" | "above";

/**
 * Laptop-only plan for the docked controls and the display panel. Every
 * rectangle stays clear of the hinge band and inside the visible region; the
 * picture is never resized.
 */
export type MirrorDeck = {
  /**
   * roomy: capsule and an inline panel fit in the deck.
   * short: capsule fits, a below panel does not (keyboard or small fold).
   * covered: not even the capsule band fits (keyboard over the deck).
   */
  readonly state: "roomy" | "short" | "covered";
  /**
   * The visible band the docked capsule may occupy: `deckRect`, or (covered)
   * the bottom of the upper pane, clamped by the safe top, the hinge and the
   * keyboard. Shorter than the capsule band means the stage scrolls it.
   */
  readonly controlsRect: MirrorRect;
  /**
   * Display options card when the popover is open. `reachable` is false when
   * the visible region cannot show the card head: the stage then refuses to
   * open instead of drawing an unreachable card.
   */
  readonly panel: {
    readonly placement: MirrorDeckPlacement;
    readonly reachable: boolean;
    readonly rect: MirrorRect;
  };
};

/**
 * Whether the current deck plan can draw the display card at all. A flat or book posture has
 * no deck and keeps today's floating card. A docked plan must be marked reachable AND carry a
 * positive area: `deriveDeck` marks a card with no room for its head unreachable, and a
 * zero-width column can still be marked reachable.
 */
export function isDeckPanelReachable(deck: MirrorDeck | null): boolean {
  return (
    deck === null ||
    (deck.panel.reachable && deck.panel.rect.width > 0 && deck.panel.rect.height > 0)
  );
}

export type MirrorLayout = {
  readonly posture: MirrorPosture;
  readonly pictureRect: MirrorRect;
  readonly deckRect: MirrorRect | null;
  readonly capsule: {
    readonly mode: "floating" | "docked";
    readonly maxWidth: number;
    /** Offset from the bottom edge (floating) or top of the deck (docked). */
    readonly bottom: number;
    readonly labels: boolean;
    /**
     * Book posture only: which side of the crease the floating capsule and
     * handle live on, derived from the hinge centre against the window
     * centre — never from the safe-area x, which a landscape cutout skews.
     */
    readonly side: "left" | "right" | null;
  };
  readonly popoverBounds: MirrorRect;
  /** Non-null exactly when posture === "laptop". */
  readonly deck: MirrorDeck | null;
};

/** Nothing may sit on the crease: 8pt each side, by the design note. */
export const MIRROR_HINGE_CLEARANCE = 8;

/** Smallest card that still shows its head and one nominal row. */
export const MIRROR_DECK_PANEL_MIN_HEIGHT = MOBILE_MIRROR_DECK.panelMinHeight;
export const MIRROR_DECK_PANEL_MIN_WIDTH = MOBILE_MIRROR_DECK.panelMinWidth;
/** Today's floating card cap, reused as the `above` height cap. */
export const MIRROR_DECK_PANEL_MAX = MOBILE_MIRROR_DECK.panelMax;

/** The gap everywhere in the deck: the docked pad, below the capsule. */
const MIRROR_DECK_GAP = 12;
/** 16pt horizontal inset of the panel inside the pane. */
const MIRROR_DECK_PANEL_INSET = 16;
/** Nominal capsule until the stage reports its measured height. */
const MIRROR_DECK_NOMINAL_CAPSULE = { height: 56, pad: 12 } as const;
/**
 * Card head: the 48dp Android close target plus its 8pt top padding. A card
 * shorter than this clips the one close control, so it is not opened.
 */
const MIRROR_DECK_PANEL_HEADER = 56;

/** Bottom the floating capsule keeps without the keyboard. */
export function floatingCapsuleBottom(safeBottom: number): number {
  return Math.max(safeBottom, 12) + 12;
}

function clampNonNegative(value: number): number {
  return Number.isFinite(value) ? Math.max(0, value) : 0;
}

/**
 * Cuts `rect` at the gesture deck's top edge when the deck crosses it. The
 * rail and slot planners can choose another slot; a fixed surface (the docked
 * panel, the revealed tuck column, the compact sheet) can only give up the
 * covered part. A zero height is what their own minimums already refuse.
 */
export function clipToInputDeck(
  rect: MirrorRect,
  inputDeck: MirrorRect | null | undefined,
): MirrorRect {
  if (inputDeck == null || !intersects(rect, inputDeck)) return rect;
  return { ...rect, height: Math.max(0, Math.min(rect.height, inputDeck.y - rect.y)) };
}

/** Centred column of the docked capsule and the inline panel. */
function deckColumn(deckRect: MirrorRect, maxWidth: number): { x: number; width: number } {
  const width = clampNonNegative(Math.min(maxWidth, deckRect.width - MIRROR_DECK_PANEL_INSET * 2));
  return { x: deckRect.x + Math.max(0, (deckRect.width - width) / 2), width };
}

/**
 * Plans the docked deck for a laptop posture. The band the controls need is `pad + measured
 * capsule + one gap`; the panel goes below it when the deck holds it, beside the capsule on a
 * wide short deck, and in the upper pane when the keyboard covers the deck. No rectangle
 * crosses the hinge or the keyboard, and the picture is never resized.
 */
function deriveDeck(args: {
  readonly hinge: MirrorHinge;
  readonly deckRect: MirrorRect;
  readonly safeTop: number;
  readonly windowHeight: number;
  readonly keyboardHeight: number;
  readonly maxWidth: number;
  readonly capsule: { readonly height: number; readonly pad: number };
  /** The gesture deck: the panel never draws over it. */
  readonly inputDeck?: MirrorRect | null;
}): MirrorDeck {
  const { hinge, deckRect, safeTop, maxWidth } = args;
  const cap = clampNonNegative(args.capsule.height);
  const pad = clampNonNegative(args.capsule.pad);
  const band = pad + cap + MIRROR_DECK_GAP;
  const hingeTop = hinge.rect.y - MIRROR_HINGE_CLEARANCE;
  const keyboardTop = args.windowHeight - clampNonNegative(args.keyboardHeight);
  /** The upper pane ends at the hinge or the keyboard, whichever comes first. */
  const visibleBottom = Math.min(hingeTop, keyboardTop);

  const state: MirrorDeck["state"] =
    deckRect.height < band
      ? "covered"
      : deckRect.height >= band + MIRROR_DECK_PANEL_MIN_HEIGHT + MIRROR_DECK_GAP
        ? "roomy"
        : "short";

  // Covered: the capsule moves to the bottom of the visible upper pane, over
  // the picture's bottom edge, and the picture keeps its size. The band is
  // clamped so it never crosses the hinge, the keyboard or the safe top; when
  // it does not fit, the stage scrolls the capsule inside this height.
  let controlsRect: MirrorRect = deckRect;
  if (state === "covered") {
    const available = clampNonNegative(visibleBottom - safeTop);
    const height = Math.min(band, available);
    controlsRect = {
      x: deckRect.x,
      y: safeTop + Math.max(0, available - height),
      width: deckRect.width,
      height,
    };
  }

  const column = deckColumn(deckRect, maxWidth);

  let panel: MirrorDeck["panel"];
  if (state === "roomy") {
    const y = deckRect.y + band;
    panel = {
      placement: "below",
      reachable: true,
      rect: {
        x: column.x,
        y,
        width: column.width,
        height: clampNonNegative(deckRect.y + deckRect.height - MIRROR_DECK_GAP - y),
      },
    };
  } else if (state === "short" && canPlacePanelBeside(deckRect, maxWidth)) {
    const x = deckRect.x + (deckRect.width + maxWidth) / 2 + MIRROR_DECK_GAP;
    panel = {
      placement: "beside",
      reachable: true,
      rect: {
        x,
        y: deckRect.y + MIRROR_DECK_GAP,
        width: clampNonNegative(
          Math.min(
            MIRROR_DECK_PANEL_MAX,
            deckRect.x + deckRect.width - MIRROR_DECK_PANEL_INSET - x,
          ),
        ),
        height: clampNonNegative(deckRect.height - MIRROR_DECK_GAP * 2),
      },
    };
  } else {
    const width = clampNonNegative(
      Math.min(MIRROR_DECK_PANEL_MAX, deckRect.width - MIRROR_DECK_PANEL_INSET * 2),
    );
    const x = deckRect.x + Math.max(0, (deckRect.width - width) / 2);
    // Above the capsule in covered, above the hinge in short: both sit in the
    // same visible upper region the controls were clamped to.
    const slotBottom =
      state === "short" ? hingeTop - MIRROR_DECK_GAP : controlsRect.y - MIRROR_DECK_GAP;
    const slotHeight = clampNonNegative(slotBottom - safeTop);
    const height = Math.min(MIRROR_DECK_PANEL_MAX, slotHeight);
    // Below the head height the close control would be clipped: refuse.
    const reachable = height >= MIRROR_DECK_PANEL_HEADER;
    panel = {
      placement: "above",
      reachable,
      rect: {
        x,
        y: Math.max(safeTop, slotBottom - height),
        width,
        height: reachable ? height : 0,
      },
    };
  }

  // The gesture deck may cover the panel's foot (or all of it): cut the card
  // at the deck's top edge and refuse it once its head no longer fits.
  const cleared = clipToInputDeck(panel.rect, args.inputDeck);
  const reachable = panel.reachable && cleared.height >= MIRROR_DECK_PANEL_HEADER;
  return {
    state,
    controlsRect,
    panel: {
      placement: panel.placement,
      reachable,
      rect: reachable ? cleared : { ...panel.rect, height: 0 },
    },
  };
}

/** A short deck can host the panel beside the capsule only with real space. */
function canPlacePanelBeside(deckRect: MirrorRect, maxWidth: number): boolean {
  const sideSpace = (deckRect.width - maxWidth) / 2 - MIRROR_DECK_GAP - MIRROR_DECK_PANEL_INSET;
  return (
    sideSpace >= MIRROR_DECK_PANEL_MIN_WIDTH &&
    deckRect.height - MIRROR_DECK_GAP * 2 >= MIRROR_DECK_PANEL_MIN_HEIGHT
  );
}

function isHorizontalLaptop(input: MirrorLayoutInput): boolean {
  const { hinge } = input;
  if (hinge === null || hinge.orientation !== "horizontal") return false;
  if (hinge.bent === true) return true;
  // iOS reports the division with no angle yet: the toggle decides.
  if (hinge.bent === null) return input.splitAtFold;
  return false;
}

function isBook(input: MirrorLayoutInput): boolean {
  const { hinge } = input;
  // An active vertical division is a book fold even when iOS reports no angle
  // (bent null): the region is only reported while it is in the way. Only a
  // flat report (false) keeps one picture.
  return hinge !== null && hinge.orientation === "vertical" && hinge.bent !== false;
}

/**
 * The page of a book fold the controls take. It follows the hinge centre against the window
 * centre, not the safe-area x (a landscape cutout can push that past any threshold) or the
 * wider usable width. Either side stays off the crease by construction.
 */
export function bookControlsSide(hinge: MirrorHinge, windowWidth: number): "left" | "right" {
  return hinge.rect.x + hinge.rect.width / 2 >= windowWidth / 2 ? "left" : "right";
}

/**
 * `deriveMirrorLayout(input)`: flat keeps the zoom-1 fit inside the safe
 * area; laptop puts the picture above the hinge and docks the capsule in the
 * deck below it; book keeps one full picture and pushes the floating capsule
 * wholly to the wider side of the crease.
 */
export function deriveMirrorLayout(input: MirrorLayoutInput): MirrorLayout {
  const w = input.window.width;
  const h = input.window.height;
  const { top, bottom, left, right } = input.safeArea;
  // Labels need medium width, the Android breakpoint, not a device class.
  const labels = deriveWindowSizeClass({ width: w, height: h }).width !== "compact";
  const maxWidth = clampNonNegative(Math.min(w - 32, 560));

  const safeRect: MirrorRect = {
    x: left,
    y: top,
    width: clampNonNegative(w - left - right),
    height: clampNonNegative(h - top - bottom),
  };

  if (isBook(input)) {
    const hinge = input.hinge as MirrorHinge;
    const creaseLeft = hinge.rect.x - MIRROR_HINGE_CLEARANCE;
    const creaseRight = hinge.rect.x + hinge.rect.width + MIRROR_HINGE_CLEARANCE;
    const side = bookControlsSide(hinge, w);
    const leftWidth = clampNonNegative(creaseLeft - left);
    const rightWidth = clampNonNegative(w - right - creaseRight);
    const sideWidth = side === "left" ? leftWidth : rightWidth;
    const sideRect: MirrorRect =
      side === "left"
        ? { x: left, y: top, width: leftWidth, height: clampNonNegative(h - top - bottom) }
        : {
            x: creaseRight,
            y: top,
            width: rightWidth,
            height: clampNonNegative(h - top - bottom),
          };
    return {
      posture: "book",
      pictureRect: safeRect,
      deckRect: null,
      capsule: {
        mode: "floating",
        maxWidth: clampNonNegative(Math.min(sideWidth - 32, maxWidth)),
        bottom: floatingCapsuleBottom(bottom) + Math.max(0, input.keyboardHeight),
        labels,
        side,
      },
      popoverBounds: sideRect,
      deck: null,
    };
  }

  if (isHorizontalLaptop(input)) {
    const hinge = input.hinge as MirrorHinge;
    const keyboard = Math.max(0, input.keyboardHeight);
    const pictureHeight = clampNonNegative(hinge.rect.y - MIRROR_HINGE_CLEARANCE - top);
    const deckY = hinge.rect.y + hinge.rect.height + MIRROR_HINGE_CLEARANCE;
    // The keyboard already covers the bottom inset when it is up, so the deck
    // ends at the nearer of the keyboard top and the safe bottom. The old sum
    // subtracted both and cut the deck short by the home indicator.
    const deckBottom = Math.min(h - bottom, h - keyboard);
    const deckHeight = clampNonNegative(deckBottom - deckY);
    const pictureRect: MirrorRect = {
      x: left,
      y: top,
      width: clampNonNegative(w - left - right),
      height: pictureHeight,
    };
    const deckRect: MirrorRect = {
      x: left,
      y: deckY,
      width: clampNonNegative(w - left - right),
      height: deckHeight,
    };
    const deck = deriveDeck({
      hinge,
      deckRect,
      safeTop: top,
      windowHeight: h,
      keyboardHeight: keyboard,
      maxWidth,
      capsule: input.dockedCapsule ?? MIRROR_DECK_NOMINAL_CAPSULE,
      inputDeck: input.inputDeck,
    });
    return {
      posture: "laptop",
      pictureRect,
      deckRect,
      capsule: { mode: "docked", maxWidth, bottom: 0, labels, side: null },
      popoverBounds: deckRect,
      deck,
    };
  }

  return {
    posture: "flat",
    pictureRect: safeRect,
    deckRect: null,
    capsule: {
      mode: "floating",
      maxWidth,
      bottom: floatingCapsuleBottom(bottom) + Math.max(0, input.keyboardHeight),
      labels,
      side: null,
    },
    popoverBounds: safeRect,
    deck: null,
  };
}

/**
 * Whether the "Split at fold" switch controls anything drawn. It is only
 * offered for a horizontal crease with no angle, and only while the split
 * actually leaves a deck: when the keyboard covers the lower pane, on and off
 * draw the same picture and the switch would change invisible bounds only.
 */
export function splitAtFoldRenders(input: Omit<MirrorLayoutInput, "splitAtFold">): boolean {
  const { hinge } = input;
  if (hinge === null || hinge.orientation !== "horizontal" || hinge.bent !== null) return false;
  const split = deriveMirrorLayout({ ...input, splitAtFold: true });
  return split.deck !== null && split.deck.state !== "covered";
}

/** Edge inset of the compact rail inside the safe area. */
const RAIL_EDGE = 8;
/** Gap between the rail and the picture band, hinge or deck. */
const RAIL_GAP = 8;

/** Free space the inactive panel keeps inside its slot, in slot space. */
export type MirrorPanelPadding = {
  readonly top: number;
  readonly right: number;
  readonly bottom: number;
  readonly left: number;
};

/**
 * The slot an inactive page draws in. The chrome plans the picture around
 * the vertical side bar whether or not it shows; with no rail there is nothing to
 * keep clear, so the page takes the local safe content instead of leaving
 * the rail's column empty. A drawn rail keeps the planned slot exactly.
 */
export function deriveInactivePanelSlot(input: {
  readonly slot: MirrorRect;
  readonly window: { readonly width: number };
  readonly safeRight: number;
  /** The vertical side bar when it draws; null when no rail is on screen. */
  readonly rail: MirrorRect | null;
}): MirrorRect {
  if (input.rail !== null) return input.slot;
  const right = Math.max(0, input.window.width - clampNonNegative(input.safeRight));
  return { ...input.slot, width: Math.max(0, right - input.slot.x) };
}

/**
 * The inactive panel draws inside the picture slot, which already excludes the top bar, the
 * vertical side bar and the reserved bottom band. It still pads the safe edges the slot can reach, the
 * floating capsule over its foot, the input deck, a rail that crosses it, and the crease it
 * spans, so centred content is never under a control or on a hinge.
 */
export function deriveInactivePanelPadding(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly slot: MirrorRect;
  readonly hinge: MirrorHinge | null;
  /** The floating capsule when it draws; docked controls live outside the slot. */
  readonly capsule?: {
    readonly mode: "floating" | "docked";
    readonly bottom: number;
    readonly height: number;
    readonly side: "left" | "right" | null;
  };
  readonly inputDeck?: MirrorRect | null;
  /** The Duo edge rail, when it could cross the slot. */
  readonly rail?: MirrorRect | null;
}): MirrorPanelPadding {
  const { window: size, safeArea: safe, slot } = input;
  const slotRight = slot.x + slot.width;
  const slotBottom = slot.y + slot.height;
  let top = clampNonNegative(safe.top - slot.y);
  let left = clampNonNegative(safe.left - slot.x);
  let right = clampNonNegative(safe.right - (size.width - slotRight));
  let bottom = clampNonNegative(safe.bottom - (size.height - slotBottom));

  const capsule = input.capsule;
  if (capsule?.mode === "floating") {
    const capsuleTop = size.height - capsule.bottom - capsule.height;
    if (capsuleTop < slotBottom) bottom = Math.max(bottom, slotBottom - capsuleTop);
  }
  const deck = input.inputDeck ?? null;
  if (deck !== null && deck.y > slot.y && deck.y < slotBottom) {
    bottom = Math.max(bottom, slotBottom - deck.y);
  }
  const rail = input.rail ?? null;
  if (rail !== null && rail.x > slot.x && rail.x < slotRight) {
    right = Math.max(right, slotRight - rail.x);
  }

  const hinge = input.hinge;
  if (hinge !== null) {
    const creaseLeft = hinge.rect.x - MIRROR_HINGE_CLEARANCE;
    const creaseRight = hinge.rect.x + hinge.rect.width + MIRROR_HINGE_CLEARANCE;
    const creaseTop = hinge.rect.y - MIRROR_HINGE_CLEARANCE;
    const creaseBottom = hinge.rect.y + hinge.rect.height + MIRROR_HINGE_CLEARANCE;
    if (hinge.orientation === "vertical" && creaseLeft < slotRight && slot.x < creaseRight) {
      // The capsule's half first: it is where the person already reaches.
      const widerRight = slotRight - creaseRight > creaseLeft - slot.x;
      const keepRight = capsule?.side === "right" || (capsule?.side !== "left" && widerRight);
      if (keepRight) left = Math.max(left, creaseRight - slot.x);
      else right = Math.max(right, slotRight - creaseLeft);
    } else if (
      hinge.orientation === "horizontal" &&
      creaseTop < slotBottom &&
      slot.y < creaseBottom
    ) {
      // Keep the roomier half, never a sliver above the crease.
      const above = creaseTop - slot.y;
      const below = slotBottom - creaseBottom;
      if (above >= below) bottom = Math.max(bottom, slotBottom - creaseTop);
      else top = Math.max(top, creaseBottom - slot.y);
    }
  }
  return { top, right, bottom, left };
}

function intersects(a: MirrorRect, b: MirrorRect): boolean {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

/**
 * Whether the Galaxy draws the picture across the whole window with the top bar, the key
 * strip and the IME floating over it: flat, no input deck, no screen reader. Opening the
 * keyboard then never shrinks the Mac's screen into a letterboxed box.
 */
export function galaxyPictureSpansWindow(input: {
  readonly platform: "ios" | "android";
  readonly hinge: MirrorHinge | null;
  readonly inputDeck?: MirrorRect | null;
  readonly screenReader?: boolean;
}): boolean {
  return (
    input.platform === "android" &&
    input.hinge === null &&
    (input.inputDeck ?? null) === null &&
    input.screenReader !== true
  );
}

/** The smallest card worth opening instead of a zero-height modal. */
export const MIRROR_POPOVER_MIN = { width: 240, height: 160 } as const;

/**
 * Where the Display/zoom card can actually open around the rail: the free
 * safe region on each side, largest-first by fixed preference, or a safe-area
 * sheet when no side holds a readable card. Null means nothing is usable and
 * the stage must not open an unusable modal with a scrim.
 */
export type MirrorPopoverSlot =
  | {
      readonly kind: "card";
      readonly placement: "above" | "below" | "left" | "right";
      readonly rect: MirrorRect;
    }
  | { readonly kind: "sheet"; readonly rect: MirrorRect };

export function derivePopoverSlot(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly rail: MirrorRect;
  /**
   * The layout's own popover area (a book posture's side of the crease), or
   * several candidate areas in preference order (a Duo's clear panes around a
   * fold): the card may never cross the hinge just because the safe area
   * spans it, and the first area that can draw it wins.
   */
  readonly bounds?: MirrorRect | readonly MirrorRect[];
  /** The trackpad deck once it exists: never covered by the card either. */
  readonly inputDeck?: MirrorRect | null;
  /** The software keyboard's settled height: the card ends above it. */
  readonly keyboardHeight?: number;
}): MirrorPopoverSlot | null {
  const { window: size, safeArea, rail } = input;
  const gap = RAIL_GAP;
  const safeLeft = safeArea.left;
  const safeRight = size.width - safeArea.right;
  const safeTop = safeArea.top;
  // The card never grows behind the keyboard, so the effective bottom is the
  // higher of the safe area and the keyboard's top edge.
  const safeBottom = resolvedKeyboardTop({
    windowHeight: size.height,
    safeArea,
    keyboardHeight: Math.max(0, input.keyboardHeight ?? 0),
  });
  const deck = input.inputDeck ?? null;
  // The caller's bounds may be stale (an old rail position or the full safe
  // area); the card must always fit the actual IME-safe rect as well.
  const safeRect: MirrorRect = {
    x: safeLeft,
    y: safeTop,
    width: safeRight - safeLeft,
    height: safeBottom - safeTop,
  };
  const requestedAreas: readonly MirrorRect[] =
    input.bounds === undefined
      ? [safeRect]
      : Array.isArray(input.bounds)
        ? (input.bounds as readonly MirrorRect[])
        : [input.bounds as MirrorRect];
  const [requested = safeRect, ...remainingAreas] = requestedAreas;
  const left = Math.max(requested.x, safeRect.x);
  const top = Math.max(requested.y, safeRect.y);
  const right = Math.min(requested.x + requested.width, safeRect.x + safeRect.width);
  const bottom = Math.min(requested.y + requested.height, safeRect.y + safeRect.height);
  const area: MirrorRect = {
    x: left,
    y: top,
    width: Math.max(0, right - left),
    height: Math.max(0, bottom - top),
  };
  /** Clamp to the layout's own area, then reject the deck. */
  const free = (rect: MirrorRect): MirrorRect | null => {
    const x = Math.max(rect.x, area.x);
    const y = Math.max(rect.y, area.y);
    const right = Math.min(rect.x + rect.width, area.x + area.width);
    const bottom = Math.min(rect.y + rect.height, area.y + area.height);
    if (right <= x || bottom <= y) return null;
    const clamped = { x, y, width: right - x, height: bottom - y };
    if (deck !== null && intersects(clamped, deck)) return null;
    return clamped;
  };
  const candidates: Array<{
    placement: "above" | "below" | "left" | "right";
    rect: MirrorRect | null;
  }> = [
    {
      placement: "above",
      rect: free({
        x: safeLeft,
        y: safeTop,
        width: safeRight - safeLeft,
        height: rail.y - gap - safeTop,
      }),
    },
    {
      placement: "below",
      rect: free({
        x: safeLeft,
        y: rail.y + rail.height + gap,
        width: safeRight - safeLeft,
        height: safeBottom - (rail.y + rail.height + gap),
      }),
    },
    {
      placement: "left",
      rect: free({
        x: safeLeft,
        y: safeTop,
        width: rail.x - gap - safeLeft,
        height: safeBottom - safeTop,
      }),
    },
    {
      placement: "right",
      rect: free({
        x: rail.x + rail.width + gap,
        y: safeTop,
        width: safeRight - (rail.x + rail.width + gap),
        height: safeBottom - safeTop,
      }),
    },
  ];
  // A small Display chip may end before the trackpad deck. The space
  // beyond both is still available when the full right slot overlaps it.
  if (deck !== null && intersects(area, deck)) {
    const x = Math.max(rail.x + rail.width, deck.x + deck.width) + gap;
    candidates.push({
      placement: "right",
      rect: free({ x, y: top, width: right - x, height: bottom - top }),
    });
  }
  // The drawn card loses 32 pt of padding inside its slot, so the slot must
  // hold the minimum CARD, not merely the minimum number.
  const usable = candidates.filter(
    (
      candidate,
    ): candidate is { placement: "above" | "below" | "left" | "right"; rect: MirrorRect } =>
      candidate.rect !== null &&
      candidate.rect.width >= MIRROR_POPOVER_MIN.width + 32 &&
      candidate.rect.height >= MIRROR_POPOVER_MIN.height,
  );
  const first = usable[0];
  if (first !== undefined) return { kind: "card", ...first };
  let sheet: MirrorRect | null = free({
    x: safeLeft + RAIL_EDGE,
    y: safeTop + RAIL_EDGE,
    width: Math.max(0, safeRight - safeLeft - 2 * RAIL_EDGE),
    height: Math.max(0, safeBottom - safeTop - 2 * RAIL_EDGE),
  });
  if (sheet !== null && intersects(sheet, rail)) {
    // The sheet keeps off the rail too: the larger free half above or below it.
    const halves = [
      { ...sheet, height: Math.max(0, rail.y - gap - sheet.y) },
      {
        ...sheet,
        y: rail.y + rail.height + gap,
        height: Math.max(0, sheet.y + sheet.height - (rail.y + rail.height + gap)),
      },
    ].filter((rect) => rect.height >= MIRROR_POPOVER_MIN.height);
    sheet = halves.sort((a, b) => b.height - a.height)[0] ?? null;
  }
  return sheet !== null &&
    sheet.width >= MIRROR_POPOVER_MIN.width &&
    sheet.height >= MIRROR_POPOVER_MIN.height
    ? { kind: "sheet", rect: sheet }
    : remainingAreas.length > 0
      ? derivePopoverSlot({ ...input, bounds: remainingAreas })
      : null;
}

/**
 * Ordered bounds for the Display/Window card on the Duo's vertical rail: the
 * trigger's pane first, then the other clear pane of a horizontal fold, never
 * under the rail. Without a horizontal fold the layout's area is the only one.
 */
export function deriveRailPickerBounds(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly hinge: MirrorHinge | null;
  readonly keyboardHeight: number;
  /** The drawn trigger: the pane holding it is tried first. */
  readonly trigger: MirrorRect;
  /** The edge rail panel: its near edge is the content boundary. */
  readonly rail: MirrorRect;
  /** The edge the rail sits on; defaults to right. */
  readonly edge?: "left" | "right";
  /** The layout's own popover area, kept when there is no horizontal fold. */
  readonly fallback: MirrorRect;
}): readonly MirrorRect[] {
  const { hinge, window: size, safeArea: safe } = input;
  const edge = input.edge ?? "right";
  // The rail's inner edge is the content boundary on either side: the panel's
  // left edge on the right, its right edge on the left.
  const railInward = clampNonNegative(
    edge === "left" ? input.rail.x + input.rail.width : input.rail.x,
  );
  if (hinge === null || hinge.orientation !== "horizontal") {
    const fallback = input.fallback;
    const fallbackRight = fallback.x + fallback.width;
    const start =
      edge === "left" ? Math.max(fallback.x, Math.min(fallbackRight, railInward)) : fallback.x;
    const end =
      edge === "left" ? fallbackRight : Math.max(fallback.x, Math.min(fallbackRight, railInward));
    return [{ ...fallback, x: start, width: clampNonNegative(end - start) }];
  }
  const w = clampNonNegative(size.width);
  const h = clampNonNegative(size.height);
  const safeLeft = clampNonNegative(safe.left);
  const safeRight = Math.max(safeLeft, clampNonNegative(w - safe.right));
  // On a left edge the pane starts at the rail's inner edge and ends at the
  // safe right; on a right edge it starts at the safe left and ends at the
  // rail's inner edge.
  const left = edge === "left" ? Math.min(safeRight, Math.max(safeLeft, railInward)) : safeLeft;
  const right = edge === "left" ? safeRight : Math.max(safeLeft, Math.min(safeRight, railInward));
  const width = clampNonNegative(right - left);
  const top = clampNonNegative(safe.top);
  // The keyboard covers the bottom inset while it is up, never both.
  const bottom = resolvedKeyboardTop({
    windowHeight: h,
    safeArea: safe,
    keyboardHeight: clampNonNegative(input.keyboardHeight),
  });
  const creaseTop = hinge.rect.y - MIRROR_HINGE_CLEARANCE;
  const creaseBottom = hinge.rect.y + hinge.rect.height + MIRROR_HINGE_CLEARANCE;
  const upper: MirrorRect = {
    x: left,
    y: top,
    width,
    height: clampNonNegative(creaseTop - top),
  };
  const lowerY = Math.max(top, creaseBottom);
  const lower: MirrorRect = {
    x: left,
    y: lowerY,
    width,
    height: clampNonNegative(bottom - lowerY),
  };
  const triggerCentre = input.trigger.y + input.trigger.height / 2;
  const creaseCentre = hinge.rect.y + hinge.rect.height / 2;
  return triggerCentre <= creaseCentre ? [upper, lower] : [lower, upper];
}

/** MirrorMenuPanel: 8 pt casing + a 48 pt header + one complete 48 pt row. */
export const MIRROR_MENU_MIN_HEIGHT = 48 + 48 + 8;

export type MirrorMenuPlacement = {
  readonly rect: MirrorRect;
  /**
   * The free area beside the rail cannot show a header and one row: the stage
   * asks the IME to leave once instead of drawing a sliver.
   */
  readonly cramped: boolean;
};

/**
 * The usable pane around an anchor: the safe area minus a crease and its
 * clearance. A menu is read and operated on one surface, so it takes the pane
 * that holds its trigger, never the far side of a tabletop or book fold.
 */
export function deriveAnchorPane(input: {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly anchor: MirrorRect;
  readonly hinge: MirrorHinge | null;
}): MirrorRect {
  const { window: size, safeArea: safe, anchor, hinge } = input;
  const safeRect: MirrorRect = {
    x: safe.left,
    y: safe.top,
    width: Math.max(0, size.width - safe.left - safe.right),
    height: Math.max(0, size.height - safe.top - safe.bottom),
  };
  if (hinge === null) return safeRect;
  const creaseLeft = hinge.rect.x - MIRROR_HINGE_CLEARANCE;
  const creaseRight = hinge.rect.x + hinge.rect.width + MIRROR_HINGE_CLEARANCE;
  const creaseTop = hinge.rect.y - MIRROR_HINGE_CLEARANCE;
  const creaseBottom = hinge.rect.y + hinge.rect.height + MIRROR_HINGE_CLEARANCE;
  const safeRight = safeRect.x + safeRect.width;
  const safeBottom = safeRect.y + safeRect.height;
  if (hinge.orientation === "vertical" && creaseLeft < safeRight && safeRect.x < creaseRight) {
    const centre = anchor.x + anchor.width / 2;
    if (centre >= (creaseLeft + creaseRight) / 2) {
      const x = Math.max(safeRect.x, creaseRight);
      return { ...safeRect, x, width: Math.max(0, safeRight - x) };
    }
    return { ...safeRect, width: Math.max(0, creaseLeft - safeRect.x) };
  }
  if (hinge.orientation === "horizontal" && creaseTop < safeBottom && safeRect.y < creaseBottom) {
    const centre = anchor.y + anchor.height / 2;
    if (centre >= (creaseTop + creaseBottom) / 2) {
      const y = Math.max(safeRect.y, creaseBottom);
      return { ...safeRect, y, height: Math.max(0, safeBottom - y) };
    }
    return { ...safeRect, height: Math.max(0, creaseTop - safeRect.y) };
  }
  return safeRect;
}

/**
 * The anchored More menu: an inward card ending before the rail, inside the
 * free area above the IME. Only a trigger in the same column needs vertical clearance.
 */
export function deriveMirrorMenuRect(input: {
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  /** The trigger the menu belongs to. */
  readonly anchor: MirrorRect;
  /** Left edge of the rail surface: the menu stays inward of it. */
  readonly railX: number;
  /** The IME and accessory-safe bottom already resolved by the chrome. */
  readonly bottom: number;
  /** The trigger's safe pane: the card never crosses a fold or deck edge. */
  readonly bounds?: MirrorRect;
  readonly gap?: number;
  readonly maxWidth?: number;
  readonly maxHeight?: number;
}): MirrorMenuPlacement {
  const gap = Math.max(0, input.gap ?? 8);
  const maxWidth = Math.max(0, input.maxWidth ?? 280);
  const maxHeight = Math.max(0, input.maxHeight ?? 440);
  const bounds = input.bounds;
  const top = Math.max(input.safeArea.top, bounds?.y ?? input.safeArea.top) + gap;
  const bottom = Math.max(
    top,
    Math.min(input.bottom, bounds !== undefined ? bounds.y + bounds.height : input.bottom),
  );
  // The card keeps the 12 pt safe margin on its inward edge, then the rail gap.
  const leftLimit = Math.max(input.safeArea.left, bounds?.x ?? input.safeArea.left) + 12;
  const rightLimit = Math.min(
    input.railX,
    bounds !== undefined ? bounds.x + bounds.width : input.railX,
  );
  const width = Math.min(maxWidth, Math.max(0, rightLimit - gap - leftLimit));
  const x = rightLimit - gap - width;
  const area = Math.max(0, bottom - top);
  if (input.anchor.x >= input.railX) {
    // The button is beside the card, so its row does not cut the usable pane in two.
    const height = Math.min(maxHeight, area);
    const y = Math.max(top, Math.min(input.anchor.y, bottom - height));
    return { rect: { x, y, width, height }, cramped: area < MIRROR_MENU_MIN_HEIGHT };
  }
  const below = input.anchor.y + input.anchor.height + gap;
  const roomBelow = Math.max(0, bottom - below);
  const roomAbove = Math.max(0, input.anchor.y - gap - top);
  const useBelow = roomBelow >= MIRROR_MENU_MIN_HEIGHT;
  const useAbove = !useBelow && roomAbove >= MIRROR_MENU_MIN_HEIGHT;
  const height = Math.min(maxHeight, useBelow ? roomBelow : useAbove ? roomAbove : area);
  const preferredY = useBelow ? below : useAbove ? input.anchor.y - gap - height : input.anchor.y;
  const y = Math.max(top, Math.min(preferredY, bottom - height));
  return {
    rect: { x, y, width, height },
    cramped: area < MIRROR_MENU_MIN_HEIGHT,
  };
}
