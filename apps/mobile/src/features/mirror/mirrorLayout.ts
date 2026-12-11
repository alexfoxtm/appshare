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
 */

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
};

export type MirrorPosture = "flat" | "laptop" | "book";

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
};

/** Nothing may sit on the crease: 8pt each side, by the design note. */
export const MIRROR_HINGE_CLEARANCE = 8;

function clampNonNegative(value: number): number {
  return Number.isFinite(value) ? Math.max(0, value) : 0;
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
 * area; laptop puts the picture above the hinge and docks the capsule at the
 * top of the deck below it; book keeps one full picture and pushes the
 * floating capsule wholly to the wider side of the crease.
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
        bottom: Math.max(bottom, 12) + 12 + Math.max(0, input.keyboardHeight),
        labels,
        side,
      },
      popoverBounds: sideRect,
    };
  }

  if (isHorizontalLaptop(input)) {
    const hinge = input.hinge as MirrorHinge;
    const pictureHeight = clampNonNegative(hinge.rect.y - MIRROR_HINGE_CLEARANCE - top);
    const deckY = hinge.rect.y + hinge.rect.height + MIRROR_HINGE_CLEARANCE;
    const deckHeight = clampNonNegative(
      h - deckY - bottom - Math.max(0, input.keyboardHeight),
    );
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
    return {
      posture: "laptop",
      pictureRect,
      deckRect,
      capsule: { mode: "docked", maxWidth, bottom: 0, labels, side: null },
      popoverBounds: deckRect,
    };
  }

  return {
    posture: "flat",
    pictureRect: safeRect,
    deckRect: null,
    capsule: {
      mode: "floating",
      maxWidth,
      bottom: Math.max(bottom, 12) + 12 + Math.max(0, input.keyboardHeight),
      labels,
      side: null,
    },
    popoverBounds: safeRect,
  };
}
