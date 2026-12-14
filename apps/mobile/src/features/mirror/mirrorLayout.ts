/**
 * Pure viewer geometry for the Mirror route (round 1/3 of the viewer lane).
 *
 * One hierarchy on every device class; this module picks the rectangles and
 * the capsule mode, and the screens draw them. No platform, view or wire
 * dependency: call it in unit tests with vectors for phone, pad, Duo and
 * Galaxy postures.
 *
 * Design source: `orca/tmp/appshare-mobile-070/design/receipt.md` §Design.
 * The module contract (`modules/appshare-mirror`) owns zoom and fit; this
 * file only decides where the picture, deck, capsule and popover go.
 *
 * Round 3 (tabletop deck): the picture keeps its rectangle in every laptop
 * state. An additive `deck` field plans the docked controls and the display
 * panel inside the region that is actually visible: the safe top, the hinge
 * and the keyboard all bound it. A pane too short for the measured capsule is
 * still reachable (the stage scrolls it), and a card with no room for its
 * head is marked unreachable instead of opening at zero height.
 */

import { MOBILE_MIRROR_DECK } from "../../lib/designTokens";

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
 * Whether the current deck plan can draw the display card at all. A flat or
 * book posture has no deck and keeps today's floating card. A docked plan
 * must be marked reachable AND carry a positive area: `deriveDeck` marks a
 * card with no room for its head unreachable, and a zero-width column can
 * still be marked reachable, so the area is checked here too.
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
 * Plans the docked deck for a laptop posture. The band the controls need is
 * `pad + measured capsule + one gap`; the panel goes below that band when the
 * deck holds it, beside the capsule on a wide short deck, and in the upper
 * pane when the keyboard covers the deck. No rectangle crosses the hinge or
 * the keyboard, and the picture is never resized.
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
  // Book needs a real bent signal; a null iOS crease stays flat.
  return hinge !== null && hinge.orientation === "vertical" && hinge.bent === true;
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
  const labels = w >= 600;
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
    // The side follows the hinge centre against the window centre — not the
    // safe-area x, which a landscape cutout can push past any threshold —
    // and not the wider usable width. Either side stays off the crease by
    // construction; a cutout may leave the picked side narrower, never
    // crossed.
    const hingeCentre = hinge.rect.x + hinge.rect.width / 2;
    const side: "left" | "right" = hingeCentre >= w / 2 ? "left" : "right";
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

/** Edge inset of the compact rail inside the safe area. */
const RAIL_EDGE = 8;
/** Gap between the rail and the picture band, hinge or deck. */
const RAIL_GAP = 8;
/** One column of labelled chips (the Disconnect chip plus side padding). */
const RAIL_COLUMN_WIDTH = 148;
/** The tucked handle's target: Android's 48 dp minimum, a comfortable iOS target. */
const RAIL_TUCK_SIZE = 48;

/**
 * Where the compact controls sit: one group, never a second pill over the
 * picture or the remote Dock. The slot priority is measured, never name-based:
 * a safe right column when a vertical crease leaves one in landscape, the
 * bottom letterbox band, the top band only when the bottom is occupied, else a
 * tuck. Laptop posture keeps the existing deck and gets no rail.
 */
export type MirrorControlRail =
  | {
      readonly kind: "rail";
      readonly slot: "right" | "bottom" | "top";
      readonly rect: MirrorRect;
      /** One vertical column instead of one horizontal row. */
      readonly column: boolean;
    }
  | { readonly kind: "tuck"; readonly rect: MirrorRect };

export type MirrorControlRailInput = {
  readonly window: { readonly width: number; readonly height: number };
  readonly safeArea: {
    readonly top: number;
    readonly bottom: number;
    readonly left: number;
    readonly right: number;
  };
  readonly hinge: MirrorHinge | null;
  readonly keyboardHeight: number;
  /** The interactive picture slot (`deriveMirrorLayout().pictureRect`). */
  readonly pane: MirrorRect;
  /** The remote picture's native size; null until a viewport reports it. */
  readonly picture: { readonly width: number; readonly height: number } | null;
  /**
   * Measured capsule sizes. A column stacks the chips, so its height is
   * measured separately; sharing one value made the right slot oscillate
   * right -> tuck -> right as the layout changed shape.
   */
  readonly capsule: {
    readonly height: number;
    readonly width: number;
    readonly columnHeight?: number;
  };
  /** Current viewer zoom; above 1 the picture covers the pane (no letterbox). */
  readonly zoom?: number;
  /** The gesture lane's trackpad deck: never covered. */
  readonly inputDeck?: MirrorRect | null;
  /**
   * The stage's "Split at fold" toggle; mirrors `MirrorLayoutInput.splitAtFold`.
   * Read only while a horizontal crease reports no angle (`bent` null): the
   * toggle then decides laptop against flat, exactly as `deriveMirrorLayout`
   * does. Absent keeps the old default (a null crease reads as laptop), so
   * existing callers are unchanged.
   */
  readonly splitAtFold?: boolean;
  /**
   * The tucked handle's target. Android needs 48 dp; iOS accepts 44, which is
   * what lets the handle fit a strip that 48 would overrun.
   */
  readonly tuckSize?: number;
  /**
   * The slot chosen when the keyboard appeared. It is kept while it still
   * fits, so intermediate IME heights cannot flip the row between bottom and
   * top; the normal priority decides when it no longer fits.
   */
  readonly preferred?: "bottom" | "top" | null;
};

function intersects(a: MirrorRect, b: MirrorRect): boolean {
  return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

/** The picture as the native view fits it inside the pane, centred. */
function fittedPicture(
  pane: MirrorRect,
  picture: { readonly width: number; readonly height: number } | null,
): MirrorRect {
  if (picture === null || picture.width <= 0 || picture.height <= 0) return pane;
  if (!(pane.width > 0) || !(pane.height > 0)) return pane;
  const scale = Math.min(pane.width / picture.width, pane.height / picture.height);
  const width = picture.width * scale;
  const height = picture.height * scale;
  return {
    x: pane.x + (pane.width - width) / 2,
    y: pane.y + (pane.height - height) / 2,
    width,
    height,
  };
}

/** Conservative Dock zone: the bottom eighth of the picture, its centre two fifths. */
function dockZone(fitted: MirrorRect): MirrorRect {
  const width = fitted.width * 0.4;
  const height = fitted.height * 0.08;
  return {
    x: fitted.x + (fitted.width - width) / 2,
    y: fitted.y + fitted.height - height,
    width,
    height,
  };
}

export function deriveControlRail(input: MirrorControlRailInput): MirrorControlRail {
  const { window, safeArea, hinge, pane, capsule } = input;
  const height = Math.max(0, capsule.height);
  const keyboardTop = window.height - Math.max(0, input.keyboardHeight);
  const safeBottom = window.height - safeArea.bottom;
  // At Fill or any zoom above 1 the picture covers the pane, so the letterbox
  // bands are gone even while a gesture keeps the viewport transiently null.
  const fitted = (input.zoom ?? 1) > 1 ? pane : fittedPicture(pane, input.picture);
  const dock = dockZone(fitted);
  // A book posture's rows stay on the chosen side of the crease: centering in
  // the whole pane would draw the row across it.
  const book = hinge !== null && hinge.orientation === "vertical";
  const hingeCentre = book ? hinge.rect.x + hinge.rect.width / 2 : 0;
  const sideX = book
    ? hingeCentre < window.width / 2
      ? pane.x
      : hinge.rect.x + hinge.rect.width
    : pane.x;
  const sideWidth = book
    ? hingeCentre < window.width / 2
      ? hinge.rect.x - pane.x
      : pane.x + pane.width - (hinge.rect.x + hinge.rect.width)
    : pane.width;
  const rowWidth = Math.max(0, Math.min(capsule.width, sideWidth - 2 * RAIL_EDGE));
  const centeredX = sideX + (sideWidth - rowWidth) / 2;

  // The rail hugs the safe edge it belongs to (the capsule's existing 12 pt
  // contract at the bottom, the safe top above), and is admitted only while
  // that exact rect clears the fitted picture.
  const bottomRect: MirrorRect = {
    x: centeredX,
    y: Math.min(safeBottom, keyboardTop) - 12 - height,
    width: rowWidth,
    height,
  };
  const bottomFits =
    height > 0 &&
    rowWidth > 0 &&
    bottomRect.y >= pane.y + RAIL_GAP &&
    !intersects(bottomRect, fitted) &&
    (input.inputDeck == null || !intersects(bottomRect, input.inputDeck));

  const topRect: MirrorRect = {
    x: centeredX,
    y: safeArea.top + RAIL_EDGE,
    width: rowWidth,
    height,
  };
  const topFits =
    height > 0 &&
    rowWidth > 0 &&
    topRect.y + height <= keyboardTop - RAIL_GAP &&
    !intersects(topRect, fitted) &&
    (input.inputDeck == null || !intersects(topRect, input.inputDeck));

  // A laptop deck owns the controls; this rail is for flat and book panes.
  // A null crease follows the same toggle the layout reads: with the split
  // off the posture is flat, so the bottom/top/tuck bands decide, never the
  // deck that does not exist.
  const laptop =
    hinge !== null &&
    hinge.orientation === "horizontal" &&
    (hinge.bent ?? input.splitAtFold ?? true);
  if (!laptop) {
    // Right column: the measured Duo-landscape shape - a vertical crease, a
    // landscape window and real column width right of it. No device name.
    const rightEdge =
      hinge === null ? 0 : window.width - (hinge.rect.x + hinge.rect.width) - safeArea.right;
    if (
      hinge !== null &&
      hinge.orientation === "vertical" &&
      window.width > window.height &&
      rightEdge >= RAIL_COLUMN_WIDTH + RAIL_EDGE
    ) {
      const x = hinge.rect.x + hinge.rect.width + RAIL_EDGE;
      let top = safeArea.top + RAIL_EDGE;
      let columnBottom = Math.min(safeBottom, keyboardTop) - RAIL_EDGE;
      // Any overlap with the trackpad deck, partial included, is excluded.
      const deck = input.inputDeck ?? null;
      const deckOverlapsX =
        deck !== null && deck.x < x + RAIL_COLUMN_WIDTH && x < deck.x + deck.width;
      if (deck !== null && deckOverlapsX && deck.y + deck.height > top && deck.y < columnBottom) {
        if (deck.y + deck.height - top < columnBottom - deck.y)
          top = deck.y + deck.height + RAIL_GAP;
        else columnBottom = deck.y - RAIL_GAP;
      }
      if (intersects({ x, y: top, width: RAIL_COLUMN_WIDTH, height: columnBottom - top }, dock)) {
        columnBottom = Math.min(columnBottom, dock.y - RAIL_GAP);
      }
      const columnHeight = Math.max(0, columnBottom - top);
      const columnNeeds = Math.max(height, input.capsule.columnHeight ?? height);
      if (columnHeight >= columnNeeds + RAIL_EDGE) {
        return {
          kind: "rail",
          slot: "right",
          column: true,
          rect: { x, y: top, width: RAIL_COLUMN_WIDTH, height: columnHeight },
        };
      }
    }
    // The bottom stays the home slot with the keyboard up: it is the animated
    // one (base + lift = settled). The session's pinned choice only damps the
    // intermediate heights, it never forbids the bottom.
    if (input.preferred === "top" && topFits) {
      return { kind: "rail", slot: "top", column: false, rect: topRect };
    }
    if (bottomFits) return { kind: "rail", slot: "bottom", column: false, rect: bottomRect };
    if (topFits) return { kind: "rail", slot: "top", column: false, rect: topRect };
  }
  // The caller enforces Android's 48 dp minimum; the model accepts iOS's 44.
  const tuckSize = Math.max(1, input.tuckSize ?? RAIL_TUCK_SIZE);
  let tuckX = Math.max(
    safeArea.left + RAIL_EDGE,
    window.width - safeArea.right - RAIL_EDGE - tuckSize,
  );
  if (hinge !== null && hinge.orientation === "vertical") {
    const creaseLeft = hinge.rect.x - RAIL_GAP;
    const creaseRight = hinge.rect.x + hinge.rect.width + RAIL_GAP;
    if (tuckX < creaseRight && creaseLeft < tuckX + tuckSize) {
      const leftRoom = creaseLeft - (safeArea.left + RAIL_EDGE);
      const rightRoom = window.width - safeArea.right - RAIL_EDGE - creaseRight;
      tuckX =
        rightRoom >= leftRoom
          ? creaseRight
          : Math.max(safeArea.left + RAIL_EDGE, creaseLeft - tuckSize);
    }
  }
  let tuckY = Math.max(safeArea.top + RAIL_EDGE, Math.min(keyboardTop, safeBottom) - 12 - tuckSize);
  const blockedRects: Array<MirrorRect | null> = [dock, input.inputDeck ?? null];
  if (hinge !== null && hinge.orientation === "horizontal") {
    blockedRects.push({
      x: 0,
      y: hinge.rect.y - RAIL_GAP,
      width: window.width,
      height: hinge.rect.height + 2 * RAIL_GAP,
    });
  }
  // The handle keeps out of the Dock zone, the trackpad deck and the crease.
  for (const blocked of blockedRects) {
    if (blocked === null) continue;
    const handle = { x: tuckX, y: tuckY, width: tuckSize, height: tuckSize };
    if (intersects(handle, blocked)) {
      tuckY = Math.max(safeArea.top + RAIL_EDGE, blocked.y - RAIL_GAP - tuckSize);
    }
  }
  return {
    kind: "tuck",
    rect: { x: tuckX, y: tuckY, width: tuckSize, height: tuckSize },
  };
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
   * The layout's own popover area (a book posture's side of the crease): the
   * card may never cross the hinge just because the safe area spans it.
   */
  readonly bounds?: MirrorRect;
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
  const safeBottom = Math.min(
    size.height - safeArea.bottom,
    size.height - Math.max(0, input.keyboardHeight ?? 0),
  );
  const deck = input.inputDeck ?? null;
  // The caller's bounds may be stale (an old rail position or the full safe
  // area); the card must always fit the actual IME-safe rect as well.
  const safeRect: MirrorRect = {
    x: safeLeft,
    y: safeTop,
    width: safeRight - safeLeft,
    height: safeBottom - safeTop,
  };
  const requested = input.bounds ?? safeRect;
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
    : null;
}
